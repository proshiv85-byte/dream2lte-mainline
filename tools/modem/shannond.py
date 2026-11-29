#!/usr/bin/env python3
# Minimal Samsung Shannon modem daemon for the mainline samsung-shannon driver.
#
# Owns /dev/umts_ipc0 (Samsung IPC), /dev/umts_rfs0 (RFS: the CP's file
# access to the AP) and /dev/umts_router (3GPP AT commands), logs the IPC
# traffic, answers the CP's NV read/write requests against a working copy of
# nv_data.bin, configures rmnetN when the CP reports the IP of a data call,
# and takes commands on a UNIX socket (see tools/modem/shc):
#
#   at <command>            AT command, returns the response
#   ipc <hex>               raw IPC message "group index type data..."
#   radio on|off            IPC_PWR_PHONE_STATE normal / low power
#   mobiledata on|off       GPRS mobile data setting
#   pdp define <cid> <apn>  GPRS define PDP context (IPv4)
#   pdp lte <cid> <apn>     LTE initial attach profile
#   pdp up|down <cid>       activate / deactivate the PDP context
#   status                  SIM / phone state / data calls seen so far
#
# The message layouts are those of Samsung's libsec-ril (IpcProtocol41*).
# This is a test tool, not a RIL: no SMS, calls, PIN entry or roaming logic.
import os, select, socket, struct, subprocess, sys, time

NV = os.environ.get('NV', '/root/modem/cbdroot/efs/nv_data.bin')
SOCK = os.environ.get('SOCK', '/run/shannon.sock')
LOG = open(os.environ.get('LOG', '/root/modem/shannond.log'), 'a', buffering=1)
AT_TIMEOUT = float(os.environ.get('AT_TIMEOUT', '30'))
t0 = time.time()
state = {'sim': None, 'phone': None, 'calls': {}}


def log(*a):
    LOG.write('%9.3f ' % (time.time() - t0) + ' '.join(str(x) for x in a) + '\n')


ipc = os.open('/dev/umts_ipc0', os.O_RDWR)
rfs = os.open('/dev/umts_rfs0', os.O_RDWR)
rt = os.open('/dev/umts_router', os.O_RDWR)
mseq = 0


def ipc_send(body):
    global mseq
    mseq = (mseq + 1) & 0xff or 1
    pkt = struct.pack('<HBB', 4 + len(body), mseq, 0) + body
    os.write(ipc, pkt)
    log('ipc <-', pkt[:40].hex(' '))
    return mseq


# ------------------------------------------------------------ IPC builders
def msg_phone_state(on):
    return bytes([0x01, 0x07, 0x01]) + struct.pack('<H', 0x0202 if on else 0x0001)


def msg_mobile_data(on):
    return bytes([0x0d, 0x1d, 0x03, int(on), int(on)])


def msg_define_pdp(cid, apn):
    return bytes([0x0d, 0x01, 0x03, 1, cid, 2]) + apn.encode().ljust(101, b'\0') + bytes(23)


def msg_lte_attach(cid, apn):
    return (bytes([0x0d, 0x14, 0x03, 1, cid, 2]) + apn.encode().ljust(101, b'\0') +
            bytes(23) + bytes(200) + bytes([0, 2, 0]))


def msg_pdp_state(cid, up):
    return bytes([0x0d, 0x04, 0x03, int(up), cid]) + bytes(244 - 5)


# ------------------------------------------------------------ IPC input
def ipc_input(b):
    if len(b) < 7:
        log('ipc short', b.hex(' '))
        return
    l, ms, a, g, i, ty = struct.unpack('<HBBBBB', b[:7])
    d = b[7:]
    log('ipc %02x%02x t%d mseq %d aseq %d: %s' % (g, i, ty, ms, a, d[:72].hex(' ')))
    if (g, i) == (0x05, 0x01) and d:          # SIM (PIN) status
        state['sim'] = d[0]
    elif (g, i) == (0x01, 0x07) and d:        # phone state
        state['phone'] = d[0]
    elif (g, i) == (0x0d, 0x09) and len(d) >= 15:   # GPRS IP configuration
        cid, ip = d[0], '.'.join(str(x) for x in d[3:7])
        dns = ['.'.join(str(x) for x in d[7:11]), '.'.join(str(x) for x in d[11:15])]
        state['calls'][cid] = (ip, dns)
        dev = 'rmnet%d' % (cid - 1)
        log('data call cid %d: %s dns %s -> %s' % (cid, ip, dns, dev))
        subprocess.run(['ip', 'addr', 'flush', 'dev', dev])
        subprocess.run(['ip', 'addr', 'add', ip + '/32', 'dev', dev])
        subprocess.run(['ip', 'link', 'set', dev, 'up'])
        with open('/run/shannon-%s.dns' % dev, 'w') as f:
            f.write(''.join('nameserver %s\n' % x for x in dns))


# ------------------------------------------------------------ RFS
rfs_buf = b''


def rfs_handle(msg):
    length, cmd, rid = struct.unpack('<IBB', msg[:6])
    data = msg[6:]
    if cmd == 0x01 and len(data) >= 8:          # NV read item
        off, ln = struct.unpack('<II', data[:8])
        with open(NV, 'rb') as f:
            f.seek(off)
            d = f.read(ln)
        body = struct.pack('<BII', 1, off, len(d)) + d
        log('rfs NV read off %#x len %#x' % (off, ln))
    elif cmd == 0x02 and len(data) >= 8:        # NV write item
        off, ln = struct.unpack('<II', data[:8])
        d = data[8:8 + ln]
        with open(NV, 'r+b') as f:
            f.seek(off)
            f.write(d)
        body = struct.pack('<BII', 1, off, len(d))
        log('rfs NV write off %#x len %#x' % (off, ln))
    elif cmd == 0x11 and len(data) >= 8:        # open file: not served yet
        flags, plen = struct.unpack('<II', data[:8])
        log('rfs open %r flags %#x -> ENOENT' % (data[8:8 + plen], flags))
        body = struct.pack('<iI', -1, 2)
    else:
        log('rfs unhandled cmd %#x id %d len %d: %s' % (cmd, rid, length, msg[:48].hex(' ')))
        return
    os.write(rfs, struct.pack('<IBB', 6 + len(body), cmd, rid) + body)


def rfs_input(b):
    global rfs_buf
    rfs_buf += b
    while len(rfs_buf) >= 6:
        length = struct.unpack('<I', rfs_buf[:4])[0]
        if length < 6 or length > 0x200000:
            log('rfs bad length', length, rfs_buf[:16].hex(' '))
            rfs_buf = b''
            return
        if len(rfs_buf) < length:
            return
        msg, rfs_buf = rfs_buf[:length], rfs_buf[length:]
        rfs_handle(msg)


# ------------------------------------------------------------ AT
at_buf = b''
at_queue = []      # [(conn, command)], the head is the one sent
at_deadline = 0


def at_send_next():
    global at_buf, at_deadline
    at_buf = b''
    if at_queue:
        at_deadline = time.time() + AT_TIMEOUT
        os.write(rt, at_queue[0][1].encode() + b'\r')
        log('at <-', at_queue[0][1])


def at_done(text):
    conn, _ = at_queue.pop(0)
    reply(conn, text)
    at_send_next()


def at_input(b):
    global at_buf
    at_buf += b
    if at_queue:
        if b'\r\nOK\r\n' in at_buf or b'ERROR' in at_buf:
            at_done(at_buf.decode(errors='replace'))
    else:
        for line in at_buf.split(b'\r\n'):
            if line.strip():
                log('at unsolicited:', line.decode(errors='replace'))
        at_buf = b''


def reply(conn, text):
    try:
        conn.sendall(text.encode() + b'\n.\n')
    except OSError:
        pass


def command(conn, line):
    w = line.split()
    if not w:
        return reply(conn, '')
    if w[0] == 'at':
        at_queue.append((conn, line[3:]))
        if len(at_queue) == 1:
            at_send_next()
        return
    try:
        if w[0] == 'ipc':
            s = ipc_send(bytes.fromhex(line[4:]))
        elif w[0] == 'radio':
            s = ipc_send(msg_phone_state(w[1] == 'on'))
        elif w[0] == 'mobiledata':
            s = ipc_send(msg_mobile_data(w[1] == 'on'))
        elif w[:2] == ['pdp', 'define']:
            s = ipc_send(msg_define_pdp(int(w[2]), w[3]))
        elif w[:2] == ['pdp', 'lte']:
            s = ipc_send(msg_lte_attach(int(w[2]), w[3]))
        elif w[0] == 'pdp' and w[1] in ('up', 'down'):
            s = ipc_send(msg_pdp_state(int(w[2]), w[1] == 'up'))
        elif w[0] == 'status':
            return reply(conn, 'sim %s phone %s calls %s' % (
                None if state['sim'] is None else hex(state['sim']),
                state['phone'], state['calls']))
        else:
            return reply(conn, 'unknown command')
    except (IndexError, ValueError) as e:
        return reply(conn, 'bad arguments: %s' % e)
    reply(conn, 'sent mseq %d' % s)


# ------------------------------------------------------------ main loop
try:
    os.unlink(SOCK)
except FileNotFoundError:
    pass
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
srv.bind(SOCK)
srv.listen(4)
clients = {}
log('started')

while True:
    r, _, _ = select.select([ipc, rfs, rt, srv] + list(clients), [], [], 1)
    if at_queue and time.time() > at_deadline:
        at_done(at_buf.decode(errors='replace') + '\n(timeout)')
    for f in r:
        if f == srv:
            c, _ = srv.accept()
            clients[c] = b''
        elif f in clients:
            d = f.recv(4096)
            if not d:
                del clients[f]
                # drop its queued AT commands (not the one already sent)
                at_queue[1:] = [q for q in at_queue[1:] if q[0] != f]
                f.close()
                continue
            clients[f] += d
            while b'\n' in clients[f]:
                line, clients[f] = clients[f].split(b'\n', 1)
                command(f, line.decode().strip())
        else:
            b = os.read(f, 65536)
            if not b:
                continue
            if f == ipc:
                ipc_input(b)
            elif f == rfs:
                rfs_input(b)
            else:
                at_input(b)

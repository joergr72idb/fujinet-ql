/* FujiBus on the QL (see fujibus.h). C68, QDOS serial channel.
 *
 * Port of fujinet-cpc's cpc/fujibus.c: the packet code is the same, only the transport differs -
 * a QDOS channel (IO.SSTRG out, IO.FBYTE in with a timeout in frames) instead of the CPC
 * board's I/O ports.
 */
#include <string.h>
#include <qdos.h>
#include "fujibus.h"

#define SLIP_END 0xC0
#define SLIP_ESC 0xDB
#define SLIP_ESC_END 0xDC
#define SLIP_ESC_ESC 0xDD

/* timeouts in frames (50 a second): the first byte of a reply can take long (an HTTP open
   waits for the server), the rest of a frame follows at line speed */
#define FIRST_BYTE_FRAMES 500
#define NEXT_BYTE_FRAMES  50

static chanid_t line = -1;
static u8 dev, cmd, nparams;
static u8 psize[FB_MAX_PARAMS];
static u16 pval[FB_MAX_PARAMS];
static const u8 *payload;
static u16 payload_len;
static u8 pkt[FB_MAX_PACKET];               /* the request, then the reply */
static u8 wire[2 * FB_MAX_PACKET + 2];      /* the request SLIP-framed */

long fb_bytes_out, fb_bytes_in;

#ifdef FB_ROMPORT
/* phase 2: the FujiNet board in the ROM port (docs/romport.md). The port has no write line: a read
   of $FE00+b sends b, $FF00 gives the next byte from FujiNet, $FF01 is the status. */
#define RP(a)       (*(volatile u8 *)(a))
#define RP_TX       0xFE00L
#define RP_RX       0xFF00L
#define RP_STATUS   0xFF01L
#define RP_RESET    0xFF0FL
#define RP_RXA      0x01
#define RP_TXF      0x02
#define RP_SPIN     2000                    /* status polls before giving up a frame */

u8 fb_rp_sink;                              /* reads whose value nobody needs go here: C68 drops a (void) read */

int fb_open(const char *device)
{
    (void)device;
    if (RP(0xFF04L) != 'F' || RP(0xFF05L) != 'N')
        return -7;                          /* ERR.NF: no board */
    fb_rp_sink = RP(RP_RESET);              /* both FIFOs empty: start in step */
    line = 1;
    return 0;
}

void fb_close(void)
{
    line = -1;
}

static void put(const u8 *p, u16 n)
{
    while (n--) {
        while (RP(RP_STATUS) & RP_TXF)
            ;
        fb_rp_sink = RP(RP_TX + *p++);
    }
}

/* the next byte from the board, or -1 when none came within `frames` */
static int get(short frames)
{
    int spin;

    for (;;) {
        for (spin = 0; spin < RP_SPIN; ++spin)
            if (RP(RP_STATUS) & RP_RXA) {
                ++fb_bytes_in;
                return RP(RP_RX);
            }
        if (frames-- <= 0)
            return -1;
        mt_susjb(-1, 1, 0);                 /* give the other jobs a frame */
    }
}
#else
int fb_open(const char *device)
{
    line = io_open(device, 0);
    return line < 0 ? (int)line : 0;
}

void fb_close(void)
{
    if (line >= 0)
        io_close(line);
    line = -1;
}

static void put(const u8 *p, u16 n)
{
    io_sstrg(line, -1, (void *)p, (short)n);
}
#endif

void fb_begin(u8 device, u8 command)
{
    dev = device;
    cmd = command;
    nparams = 0;
    payload = 0;
    payload_len = 0;
}

void fb_param8(u8 v)
{
    if (nparams < FB_MAX_PARAMS) {
        psize[nparams] = 1;
        pval[nparams++] = v;
    }
}

void fb_param16(u16 v)
{
    if (nparams < FB_MAX_PARAMS) {
        psize[nparams] = 2;
        pval[nparams++] = v;
    }
}

void fb_data(const void *data, u16 length)
{
    payload = (const u8 *)data;
    payload_len = length;
}

/* the 8-bit sum with the carry folded back in (FujiBusPacket::calcChecksum) */
static u8 checksum(const u8 *p, u16 n)
{
    u16 chk = 0;

    while (n--) {
        chk += *p++;
        chk = (chk >> 8) + (chk & 0xFF);
    }
    return (u8)chk;
}

/* builds the request in pkt[], returns its length */
static u16 build(void)
{
    u8 descr[FB_MAX_PARAMS], ndescr = 0, i = 0, count, used, size;
    u16 n = 6;

    while (i < nparams) {
        size = psize[i];
        count = used = 0;
        while (i + count < nparams && psize[i + count] == size && used < 4) {
            used += size;
            ++count;
        }
        descr[ndescr++] = count + (size > 1 ? 4 : 0);
        i += count;
    }
    for (i = 0; i + 1 < ndescr; ++i)
        descr[i] |= 0x80;                   /* another descriptor follows */
    for (i = 1; i < ndescr; ++i)
        pkt[n++] = descr[i];
    for (i = 0; i < nparams; ++i) {
        pkt[n++] = (u8)pval[i];
        if (psize[i] == 2)
            pkt[n++] = (u8)(pval[i] >> 8);
    }
    if (payload_len && n + payload_len <= FB_MAX_PACKET) {
        memcpy(pkt + n, payload, payload_len);
        n += payload_len;
    }
    pkt[0] = dev;
    pkt[1] = cmd;
    pkt[2] = (u8)n;
    pkt[3] = (u8)(n >> 8);
    pkt[4] = 0;
    pkt[5] = ndescr ? descr[0] : 0;
    pkt[4] = checksum(pkt, n);
    return n;
}

/* SLIP-frames n bytes of pkt[] into wire[], returns the length */
static u16 slip(u16 n)
{
    u16 w = 0, i;

    wire[w++] = SLIP_END;
    for (i = 0; i < n; ++i) {
        u8 b = pkt[i];
        if (b == SLIP_END) {
            wire[w++] = SLIP_ESC;
            wire[w++] = SLIP_ESC_END;
        } else if (b == SLIP_ESC) {
            wire[w++] = SLIP_ESC;
            wire[w++] = SLIP_ESC_ESC;
        } else
            wire[w++] = b;
    }
    wire[w++] = SLIP_END;
    return w;
}

#ifndef FB_ROMPORT
/* the next byte from the line, or -1 when none came within `frames` */
static int get(short frames)
{
    char c;

    if (io_fbyte(line, frames, &c) < 0)
        return -1;
    ++fb_bytes_in;
    return (u8)c;
}
#endif

int fb_call(void *reply, u16 max, u16 *got)
{
    u16 n, len, w;
    int c;
    u8 esc = 0, sum, d;
    short wait;

    *got = 0;
    if (line < 0)
        return FB_NOLINE;
    while (get(0) >= 0)                     /* forget bytes left from an earlier call */
        ;
    w = slip(build());
    put(wire, w);
    fb_bytes_out += w;

    /* the reply: skip to the frame start, then collect until the frame end */
    wait = FIRST_BYTE_FRAMES;
    do {
        c = get(wait);
        if (c < 0)
            return FB_TIMEOUT;
        wait = NEXT_BYTE_FRAMES;
    } while (c != SLIP_END);
    n = 0;
    for (;;) {
        c = get(NEXT_BYTE_FRAMES);
        if (c < 0)
            return FB_TIMEOUT;
        if (c == SLIP_END) {
            if (n == 0)
                continue;                   /* an empty frame: the end of an old one */
            break;
        }
        if (esc) {
            c = c == SLIP_ESC_END ? SLIP_END : SLIP_ESC;
            esc = 0;
        } else if (c == SLIP_ESC) {
            esc = 1;
            continue;
        }
        if (n < FB_MAX_PACKET)
            pkt[n++] = (u8)c;
    }

    /* check it: length, checksum, the device we asked */
    if (n < 6)
        return FB_BAD;
    len = pkt[2] | (u16)pkt[3] << 8;
    if (len != n || pkt[0] != dev)
        return FB_BAD;
    sum = pkt[4];
    pkt[4] = 0;
    if (checksum(pkt, n) != sum)
        return FB_BAD;

    /* skip the descriptors and the parameter bytes they announce, to reach the payload */
    {
        static const u8 bytes[8] = { 0, 1, 2, 3, 4, 2, 4, 4 };
        u16 pos = 6;
        d = pkt[5];
        len = bytes[d & 7];
        while (d & 0x80) {
            d = pkt[pos++];
            len += bytes[d & 7];
        }
        pos += len;
        if (pos > n)
            return FB_BAD;
        len = n - pos;
        if (len > max)
            len = max;
        if (len && reply)
            memcpy(reply, pkt + pos, len);
        *got = len;
    }
    return pkt[1] == FB_ACK ? FB_ACK : FB_NAK;
}

/* fnsrv.c - the physical layer of fndrv for phase 1: a job that serves the N1_-N8_ channels
 * through FujiBus over ser2 (ql/fujibus.c).
 *
 *   a=RESPR(2048): LBYTES win1_fndrv_bin,a: CALL a      link the driver (ql/fndrv.asm)
 *   EXEC win1_fnsrv                                     start this job (runs until removed)
 *
 * For each channel the driver has open, the job does what the driver may not do itself (no I/O
 * traps from a driver, QL Technical Guide 2.2.3):
 *   OPENING   FujiNet open with the channel's devicespec and mode -> OPEN, or FAILED (EOF queued)
 *   OPEN      output queue -> NET WRITE; NET STATUS / NET READ -> input queue while it has room;
 *             connection gone and nothing left -> EOF into the input queue (state EOF)
 *   CLOSING   send what is still queued, NET CLOSE, release the channel block, free the unit
 * The queue operations are in ql/fnq.s (supervisor mode, atomic against the driver).
 *
 * Do not remove this job while channels are open: they would wait for ever (nothing crashes -
 * the driver and the channel blocks do not live in this job's memory).
 */
#include <stdio.h>
#include <string.h>
#include <qdos.h>
#include "fujibus.h"

/* fndrv.asm: driver definition block and channel block offsets */
#define DD_SLOTS    0x30
#define DD_FLAGS    0x54
#define CH_UNIT     0x20
#define CH_STATE    0x21
#define CH_MODE     0x22
#define CH_NETOPEN  0x23
#define CH_URLLEN   0x24
#define CH_URL      0x26

#define ST_OPENING  1
#define ST_OPEN     2
#define ST_EOF      3
#define ST_FAILED   4
#define ST_CLOSING  5

long fnq_find(void);
long fnq_take(char *ch, char *buf, long max);
long fnq_give(char *ch, char *buf, long n);
long fnq_space(char *ch);
void fnq_eof(char *ch);
void fnq_release(long *slot, char *ch);

char *_endmsg = 0;                              /* a background job: no "press a key" at the end */

static char buf[520];
static char url[260];

static void net_open(char *ch)
{
    u8 unit = (u8)ch[CH_UNIT];
    u16 len = *(u16 *)(ch + CH_URLLEN), got;
    int r;

    memcpy(url, ch + CH_URL, len);
    url[len] = 0;
    fb_begin((u8)(FB_DEV_NETWORK + unit - 1), FB_NET_OPEN);
    fb_param8((u8)ch[CH_MODE]);
    fb_param8(0);                               /* no translation */
    fb_data(url, (u16)(len + 1));
    r = fb_call(0, 0, &got);
    if (r == FB_ACK) {
        ch[CH_NETOPEN] = 1;
        ch[CH_STATE] = ST_OPEN;
    } else {                                    /* only failures are shown: fnsrv's window lies under the programs' */
        printf("fnsrv: open %s mode %d failed\n", url, ch[CH_MODE]);
        fnq_eof(ch);
        ch[CH_STATE] = ST_FAILED;
    }
}

/* sends what is in the output queue; returns 1 if anything was sent */
static int net_send(char *ch)
{
    u8 dev = (u8)(FB_DEV_NETWORK + ch[CH_UNIT] - 1);
    long n;
    int any = 0;
    u16 got;

    while ((n = fnq_take(ch, buf, 512)) > 0) {
        fb_begin(dev, FB_NET_WRITE);
        fb_param16((u16)n);
        fb_data(buf, (u16)n);
        fb_call(0, 0, &got);
        any = 1;
    }
    return any;
}

/* fetches what fits into the input queue; returns 1 if anything came */
static int net_receive(char *ch)
{
    u8 dev = (u8)(FB_DEV_NETWORK + ch[CH_UNIT] - 1);
    u8 st[4];
    u16 got, waiting;
    long space = fnq_space(ch);

    if (space <= 0)
        return 0;
    fb_begin(dev, FB_NET_STATUS);
    if (fb_call(st, sizeof st, &got) != FB_ACK || got < 4)
        return 0;
    waiting = st[0] | (u16)st[1] << 8;
    if (!waiting) {
        if (!st[2]) {                           /* not connected any more: end of file */
            fnq_eof(ch);
            ch[CH_STATE] = ST_EOF;
        }
        return 0;
    }
    if (waiting > space)
        waiting = (u16)space;
    if (waiting > 512)
        waiting = 512;
    fb_begin(dev, FB_NET_READ);
    fb_param16(waiting);
    if (fb_call(buf, 512, &got) != FB_ACK || !got)
        return 0;
    fnq_give(ch, buf, got);
    return 1;
}

static void net_close(long *slot, char *ch)
{
    u16 got;

    if (ch[CH_NETOPEN]) {
        net_send(ch);
        fb_begin((u8)(FB_DEV_NETWORK + ch[CH_UNIT] - 1), FB_NET_CLOSE);
        fb_call(0, 0, &got);
    }
    fnq_release(slot, ch);
}

int main(void)
{
    char *dd = (char *)fnq_find();
    long *slots;
    int u, busy, r;

    if (!dd) {
        printf("fnsrv: fndrv is not linked - LBYTES and CALL it first\n");
        return 1;
    }
    if (dd[DD_FLAGS] & 1) {
        printf("fnsrv: the FujiNet ROM serves N1_-N8_ itself - not needed\n");
        return 1;
    }
    r = fb_open("ser2ir");
    if (r) {
        printf("fnsrv: cannot open ser2 (error %d)\n", r);
        return 1;
    }
    printf("fnsrv: serving N1_-N8_ through the " FB_LINE "\n");
    slots = (long *)(dd + DD_SLOTS);
    for (;;) {
        busy = 0;
        for (u = 0; u < 8; ++u) {
            char *ch = (char *)slots[u];
            if (!ch)
                continue;
            switch (ch[CH_STATE]) {
            case ST_OPENING:
                net_open(ch);
                busy = 1;
                break;
            case ST_OPEN:
                busy |= net_send(ch);
                busy |= net_receive(ch);
                break;
            case ST_CLOSING:
                net_close(&slots[u], ch);
                busy = 1;
                break;
            default:                            /* EOF, FAILED: wait for the close */
                break;
            }
        }
        if (!busy)
            mt_susjb(-1, 2, 0);                 /* idle: 2 frames */
    }
}

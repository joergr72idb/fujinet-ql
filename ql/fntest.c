/* fntest.c - phase 1 test: FujiBus over ser2 to FujiNet-PC.
 *
 *   EXEC_W win1_fntest;'HOST'      HOST: where the test servers run (default 127.0.0.1)
 *
 * 1. N: TCP to an echo server on HOST:6801 - write a line, read it back.
 * 2. N: HTTP GET http://HOST:6802/hello.txt - read the file.
 * Ends with "PHASE 1 OK" or "PHASE 1 FAILED". The servers: tools/test_servers.py.
 */
#include <stdio.h>
#include <string.h>
#include <qdos.h>
#include "fujibus.h"

#define ACCESS_READ 4
#define ACCESS_RW   12
#define TRANS_NONE  0

static u8 buf[520];

static const char *result(int r)
{
    switch (r) {
    case FB_ACK: return "ok";
    case FB_NAK: return "NAK";
    case FB_TIMEOUT: return "TIMEOUT";
    case FB_BAD: return "BAD REPLY";
    default: return "NO LINE";
    }
}

static int net_open(const char *url, u8 access)
{
    u16 got;
    int r;

    fb_begin(FB_DEV_NETWORK, FB_NET_OPEN);
    fb_param8(access);
    fb_param8(TRANS_NONE);
    fb_data(url, (u16)(strlen(url) + 1));
    r = fb_call(0, 0, &got);
    printf("open %s: %s\n", url, result(r));
    return r == FB_ACK;
}

static void net_close(void)
{
    u16 got;

    fb_begin(FB_DEV_NETWORK, FB_NET_CLOSE);
    fb_call(0, 0, &got);
}

/* STATUS until at least `want` bytes wait or the connection ends (max ~5 s);
   returns the bytes waiting */
static u16 net_wait(u16 want)
{
    u8 st[4];
    u16 got, waiting = 0;
    int tries;

    for (tries = 0; tries < 50; ++tries) {
        fb_begin(FB_DEV_NETWORK, FB_NET_STATUS);
        if (fb_call(st, sizeof st, &got) != FB_ACK || got < 4)
            break;
        waiting = st[0] | (u16)st[1] << 8;
        if (waiting >= want || (!st[2] && waiting))
            break;
        if (!st[2] && st[3])                    /* not connected, an error (136 = EOF) */
            break;
        mt_susjb(-1, 5, 0);                     /* wait 5 frames */
    }
    return waiting;
}

static u16 net_read(u16 n)
{
    u16 got;
    int r;

    if (n > 512)
        n = 512;
    fb_begin(FB_DEV_NETWORK, FB_NET_READ);
    fb_param16(n);
    r = fb_call(buf, sizeof buf - 1, &got);
    if (r != FB_ACK)
        printf("read: %s\n", result(r));
    buf[got] = 0;
    return got;
}

static int test_echo(const char *host)
{
    static const char msg[] = "HELLO FROM THE QL SIDE\r\n";
    char url[80];
    u16 got, n;
    int r;

    sprintf(url, "N:TCP://%s:6801/", host);
    if (!net_open(url, ACCESS_RW))
        return 0;
    fb_begin(FB_DEV_NETWORK, FB_NET_WRITE);
    fb_param16((u16)strlen(msg));
    fb_data(msg, (u16)strlen(msg));
    r = fb_call(0, 0, &got);
    printf("write %d bytes: %s\n", (int)strlen(msg), result(r));
    n = net_wait((u16)strlen(msg));
    n = net_read(n);
    printf("read %d bytes: %s", (int)n, buf);
    net_close();
    return n == strlen(msg) && !memcmp(buf, msg, n);
}

static int test_http(const char *host)
{
    char url[80];
    u16 n;

    sprintf(url, "N:HTTP://%s:6802/hello.txt", host);
    if (!net_open(url, ACCESS_READ))
        return 0;
    n = net_wait(1);
    n = net_read(n);
    printf("read %d bytes: %s", (int)n, buf);
    net_close();
    return n > 0 && strstr((char *)buf, "Hello, QL") != 0;
}

int main(int argc, char *argv[])
{
    const char *host = argc > 1 ? argv[1] : "127.0.0.1";
    int ok_echo, ok_http, r;

    printf("FujiNet for the QL - phase 1 test (" FB_LINE ")\n");
    r = fb_open("ser2ir");
    if (r) {
        printf("cannot open ser2 (error %d)\nPHASE 1 FAILED\n", r);
        return 1;
    }
    ok_echo = test_echo(host);
    printf("echo: %s\n", ok_echo ? "OK" : "FAILED");
    ok_http = test_http(host);
    printf("http: %s\n", ok_http ? "OK" : "FAILED");
    printf("line: %ld bytes out, %ld in\n", fb_bytes_out, fb_bytes_in);
    fb_close();
    printf(ok_echo && ok_http ? "PHASE 1 OK\n" : "PHASE 1 FAILED\n");
    return 0;
}

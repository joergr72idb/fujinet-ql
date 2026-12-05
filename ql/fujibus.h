/* FujiBus on the QL: packets to and from FujiNet over a QDOS serial channel (ser2).
 *
 * The packet, as fujinet-firmware's lib/bus/FujiBusPacket.cpp defines it (and fujinet-cpc's
 * tools/fujibus.py shows in Python):
 *
 *   header  device, command, length (16 bit, the whole packet), checksum, first descriptor
 *   then    more descriptors while bit 7 is set, the parameters (little-endian), the payload
 *   framed  by SLIP: 0xC0 at both ends, 0xC0 inside as 0xDB 0xDC, 0xDB inside as 0xDB 0xDD
 *
 * Every request gets one reply packet from the same device: ACK (0x06) with the answer as its
 * payload, or NAK (0x15). The 68008 is big-endian: parameters are put together byte by byte.
 *
 * Use:  fb_open("ser2ir");
 *       fb_begin(0x71, 'O'); fb_param8(12); fb_param8(0); fb_data(url, len);
 *       if (fb_call(reply, sizeof reply, &got) == FB_ACK) ...
 */
#ifndef FUJIBUS_H
#define FUJIBUS_H

typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned long u32;

/* devices (fujinet-firmware include/fujiDeviceID.h) and replies */
#define FB_DEV_FUJINET  0x70
#define FB_DEV_NETWORK  0x71    /* N1; N2-N8 are 0x72-0x78 */
#define FB_ACK          0x06
#define FB_NAK          0x15
#define FB_TIMEOUT      0       /* no reply in time */
#define FB_BAD          1       /* a reply came but was broken (length, checksum, device) */
#define FB_NOLINE       2       /* the serial channel is not open */

/* commands (fujinet-firmware include/fujiCommandID.h) */
#define FB_NET_OPEN     0x4F
#define FB_NET_CLOSE    0x43
#define FB_NET_READ     0x52
#define FB_NET_WRITE    0x57
#define FB_NET_STATUS   0x53

#ifdef FB_ROMPORT
#define FB_LINE         "ROM port"      /* phase 2: the board in the ROM port (docs/romport.md) */
#else
#define FB_LINE         "ser2"          /* phase 1 */
#endif

#define FB_MAX_PARAMS   8
#define FB_MAX_PACKET   600     /* header + descriptors + parameters + a 512-byte payload */

int  fb_open(const char *device);           /* e.g. "ser2ir": ser2, ignore handshake, raw; 0 = ok */
void fb_close(void);

void fb_begin(u8 device, u8 command);
void fb_param8(u8 v);
void fb_param16(u16 v);
void fb_data(const void *data, u16 length);

/* Sends the packet and waits for the reply. Copies at most `max` payload bytes to `reply`
   (may be 0 when no answer is expected) and their number to *got. Returns FB_ACK, FB_NAK,
   FB_TIMEOUT, FB_BAD or FB_NOLINE. */
int fb_call(void *reply, u16 max, u16 *got);

extern long fb_bytes_out, fb_bytes_in;      /* line statistics, SLIP framing included */

#endif

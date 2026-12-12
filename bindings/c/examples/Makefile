CC ?= gcc
CFLAGS ?= -Wall -Wextra -O2 -I../../../include -I../../../../zlstack-abi/include
LDFLAGS ?= -L../../../zig-out/lib -lzlstack_sdk -Wl,-rpath,../../../zig-out/lib -lpthread

TARGETS = echo_server udp_echo_server tcp_server

all: $(TARGETS)

echo_server: echo_server.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

udp_echo_server: udp_echo_server.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

tcp_server: tcp_server.c
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -f $(TARGETS)

.PHONY: all clean

#include <arpa/inet.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

static long now_us(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000000L + ts.tv_nsec / 1000L;
}

int main(int argc, char **argv) {
    int port = argc > 2 ? atoi(argv[2]) : 18080;
    const char *host = argc > 1 ? argv[1] : "127.0.0.1";
    long started = now_us();
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return 1;
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_port = htons((unsigned short)port)};
    if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) return 1;
    if (connect(fd, (struct sockaddr *)&addr, sizeof addr) != 0) {
        perror("connect");
        return 1;
    }
    const char *req = "GET / HTTP/1.1\r\nHost: interop\r\nConnection: close\r\n\r\n";
    if (write(fd, req, strlen(req)) < 0) return 1;
    char buf[4096];
    ssize_t n = read(fd, buf, sizeof buf - 1);
    if (n <= 0) return 1;
    long us = now_us() - started;
    buf[n] = 0;
    int code = 0;
    if (sscanf(buf, "HTTP/%*d.%*d %d", &code) != 1) return 1;
    printf("%d 1.1 %ld %zd\n", code, us, n);
    close(fd);
    return code == 200 ? 0 : 1;
}

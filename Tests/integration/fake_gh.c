/* A tiny client that behaves like gh on the proxy socket, for cases gh itself can't express:
 *   fake_gh once <host> <path>   one request
 *   fake_gh exec <host> <path>   one request, then exec itself and request again
 *   fake_gh wait <host> <path>   sleep 1.5 s, then one request
 * Prints the status line of each response. Built by proxy.sh with clang. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static void request(const char *host, const char *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, getenv("DL_SOCK"), sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) { printf("connect-failed\n"); return; }
    char buf[4096];
    int n = snprintf(buf, sizeof(buf), "GET %s HTTP/1.1\r\nHost: %s\r\nAuthorization: token %s\r\nConnection: close\r\n\r\n",
                     path, host, getenv("GH_TOKEN") ? getenv("GH_TOKEN") : "");
    write(fd, buf, n);
    ssize_t r = read(fd, buf, sizeof(buf) - 1);
    buf[r > 0 ? r : 0] = 0;
    char *eol = strstr(buf, "\r\n");
    if (eol) *eol = 0;
    printf("%s\n", r > 0 ? buf : "closed");
    fflush(stdout);
    close(fd);
}

int main(int argc, char **argv) {
    if (argc < 4) return 2;
    if (strcmp(argv[1], "wait") == 0) usleep(1500000);
    request(argv[2], argv[3]);
    if (strcmp(argv[1], "exec") == 0) {
        char *again[] = {argv[0], "once", argv[2], argv[3], NULL};
        execv(argv[0], again);
    }
    return 0;
}

// Linked only into the private test executable. Never contact a real account.
#include <stdlib.h>
#include <string.h>
#include <pwd.h>
#include <unistd.h>

struct message { int style; const char *text; };
struct response { char *text; int code; };
struct conversation {
    int (*ask)(int, const struct message **, struct response **, void *);
    void *data;
};

int pam_start(const char *service, const char *user, struct conversation *conv, void **out) {
    if (strcmp(service, "login") || strcmp(user, getpwuid(getuid())->pw_name)) return 1;
    *out = conv;
    return 0;
}

int pam_authenticate(struct conversation *conv, int flags) {
    if (flags != 1) return 1;
    const struct message info = {4, "Test"}, password = {1, "Password"};
    const struct message *messages[] = { &info, &password };
    struct response *result = NULL;
    if (conv->ask(2, messages, &result, conv->data)) return 1;
    if (!strcmp(result[1].text, "x")) _exit(0);
    int status = strcmp(result[1].text, "Ab") != 0;
    free(result[1].text);
    free(result);
    return status;
}

int pam_end(void *handle, int status) { return 0; }

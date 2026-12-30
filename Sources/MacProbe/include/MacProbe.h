#include <sys/types.h>
typedef void (*Visitor)(void *context, pid_t pid, const char *path);
void discover(void *context, Visitor visit);
int open_ipc(const char *path);

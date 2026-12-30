#include "MacProbe.h"
#include <libproc.h>
#include <unistd.h>
#include <string.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/stat.h>
#include <fcntl.h>


// Only writers count. A history viewer may hold hundreds of read descriptors.
static void inspect(pid_t pid, void *ctx, Visitor visit) {
    char short_name[64];
    if (proc_name(pid, short_name, sizeof short_name) <= 0 ||
        strncmp(short_name, "codex", 5)) return;
    char executable[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, executable, sizeof executable) <= 0) return;
    char *name = strrchr(executable, '/');
    if (!name || (strcmp(name, "/codex") && strncmp(name, "/codex-", 7))) return;
    if (strcmp(name, "/codex") && !strstr(name, "-apple-darwin")) return;
    visit(ctx, pid, NULL);
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0) return;
    size += 64 * sizeof(struct proc_fdinfo);
    struct proc_fdinfo *list = malloc(size);
    if (!list) return;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, list, size);
    for (int i = 0; i < bytes / (int)sizeof(*list); ++i) {
        if (list[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        struct vnode_fdinfowithpath info;
        if (proc_pidfdinfo(pid, list[i].proc_fd, PROC_PIDFDVNODEPATHINFO,
                           &info, sizeof info) != sizeof info) continue;
        if ((info.pfi.fi_openflags & FWRITE) && strstr(info.pvip.vip_path, "/rollout-"))
            visit(ctx, pid, info.pvip.vip_path);
    }
    free(list);
}

void discover(void *ctx, Visitor visit) {
    int size = proc_listpids(PROC_UID_ONLY, getuid(), NULL, 0);
    if (size <= 0) return;
    size += 256 * sizeof(pid_t);
    pid_t *ids = malloc(size);
    if (!ids) return;
    int bytes = proc_listpids(PROC_UID_ONLY, getuid(), ids, size);
    for (int i = 0; i < bytes / (int)sizeof(pid_t); ++i)
        if (ids[i] > 0) inspect(ids[i], ctx, visit);
    free(ids);
}

int open_ipc(const char *path) {
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    struct stat st;
    if (strlcpy(addr.sun_path, path, sizeof addr.sun_path) >= sizeof addr.sun_path ||
        lstat(path, &st) || !S_ISSOCK(st.st_mode) || st.st_uid != getuid()) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int yes = 1;
    uid_t uid;
    gid_t gid;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) || fcntl(fd, F_SETFL, O_NONBLOCK) ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes) ||
        connect(fd, (struct sockaddr *)&addr, sizeof addr) ||
        getpeereid(fd, &uid, &gid) || uid != getuid()) {
        close(fd);
        return -1;
    }
    return fd;
}

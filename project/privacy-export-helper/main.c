// Invoked through the system authorization dialog, never installed setuid.
// The only operation is clearing xattrs on one verified, freshly created file.
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <unistd.h>

static int number(const char* text, uint64_t* value) {
    if (!text || !*text || *text == '-')
        return 0;
    char* end = NULL;
    errno = 0;
    const unsigned long long parsed = strtoull(text, &end, 10);
    if (errno || !end || *end)
        return 0;
    *value = (uint64_t)parsed;
    return 1;
}

int main(int argc, char** argv) {
    if (argc != 7)
        return 64;
    const int private_job = strcmp(argv[1], "--clear") == 0;
    if (!private_job && strcmp(argv[1], "--clear-published") != 0)
        return 64;
    if (geteuid() != 0)
        return 77;
    uint64_t owner, device, inode, size;
    if (!number(argv[2], &owner) || owner == 0 || !number(argv[3], &device)
        || !number(argv[4], &inode) || !number(argv[5], &size))
        return 64;
    char* path = strdup(argv[6]);
    if (!path)
        return 71;
    char* leaf = strrchr(path, '/');
    if (!leaf || leaf == path || !leaf[1]) {
        free(path);
        return 64;
    }
    *leaf++ = 0;
    const char* job = strrchr(path, '/');
    if (private_job && (!job || strncmp(job + 1, ".ShichiZip-privacy-", strlen(".ShichiZip-privacy-")) != 0
            || (strcmp(leaf, "report.txt") != 0 && strncmp(leaf, "Shared.", 7) != 0))) {
        free(path);
        return 64;
    }
    const int parent = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat parent_info;
    if (parent < 0 || fstat(parent, &parent_info) != 0
        || (private_job && (parent_info.st_uid != owner || (parent_info.st_mode & 0777) != 0700))) {
        if (parent >= 0)
            close(parent);
        free(path);
        return 65;
    }
    const int file = openat(parent, leaf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    free(path);
    close(parent);
    struct stat info;
    if (file < 0 || fstat(file, &info) != 0 || !S_ISREG(info.st_mode)
        || info.st_uid != owner || (uint64_t)(uint32_t)info.st_dev != device
        || info.st_ino != inode || (uint64_t)info.st_size != size || info.st_nlink != 1) {
        if (file >= 0)
            close(file);
        return 65;
    }
    // Use Apple's system xattr executable for protected provenance attributes.
    // /dev/fd/0 refers to the already verified inode; no user path is passed to it.
    const pid_t child = fork();
    if (child == 0) {
        if (dup2(file, STDIN_FILENO) < 0 || fcntl(STDIN_FILENO, F_SETFD, 0) < 0)
            _exit(71);
        execl("/usr/bin/xattr", "xattr", "-c", "/dev/fd/0", (char*)NULL);
        _exit(71);
    }
    if (child < 0) {
        close(file);
        return 71;
    }
    int status = 0;
    pid_t waited;
    do {
        waited = waitpid(child, &status, 0);
    } while (waited < 0 && errno == EINTR);
    if (waited != child || !WIFEXITED(status) || WEXITSTATUS(status) != 0) {
        close(file);
        return 74;
    }
    const ssize_t remaining = flistxattr(file, NULL, 0, 0);
    close(file);
    if (remaining != 0 && !(remaining < 0 && errno == ENOTSUP)) {
        fputs("Protected extended attributes remain; cleanup was not verified.\n", stderr);
        return 74;
    }
    return 0;
}

// macOS exposes the connecting process and its sandbox through socket options
// and sandbox_check. Keep authorization independent of caller-supplied JSON.
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include <node_api.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#ifdef __linux__
static napi_value restricted(napi_env env, napi_callback_info info) {
    napi_value arg, result;
    size_t count = 1;
    int32_t fd;
    struct ucred cred;
    socklen_t size = sizeof(cred);
    if (napi_get_cb_info(env, info, &count, &arg, NULL, NULL) != napi_ok || !count ||
        napi_get_value_int32(env, arg, &fd) != napi_ok ||
        getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cred, &size) || size != sizeof(cred) ||
        cred.uid != geteuid() || cred.pid <= 0) {
        napi_throw_error(env, NULL, "Unable to verify local socket peer");
        return NULL;
    }
    if (napi_create_int32(env, cred.pid, &result) != napi_ok) return NULL;
    return result;
}
#else
#include <sys/syslimits.h>
#include <libproc.h>
#include <string.h>
#include <unistd.h>
#include "../../Playhouse/Bridge/SandboxCheck.h"

static napi_value restricted(napi_env env, napi_callback_info info) {
    napi_value args[2], result;
    size_t count = 2, length;
    int32_t fd;
    char directory[PATH_MAX];
    pid_t pid;
    uid_t uid;
    gid_t gid;
    socklen_t size = sizeof(pid);
    if (napi_get_cb_info(env, info, &count, args, NULL, NULL) != napi_ok || count != 2 ||
        napi_get_value_int32(env, args[0], &fd) != napi_ok ||
        napi_get_value_string_utf8(env, args[1], directory, sizeof(directory), &length) != napi_ok ||
        length == 0 || length >= sizeof(directory) - 1 ||
        getpeereid(fd, &uid, &gid) || uid != geteuid() ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) || pid <= 0) {
        napi_throw_error(env, NULL, "Unable to verify local socket peer");
        return NULL;
    }
    if (!strcmp(directory, "legacy-daemon")) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        const char suffix[] = "/Contents/MacOS/playhouse-daemon";
        int n = proc_pidpath(pid, path, sizeof(path));
        int legacy = n >= (int)sizeof(suffix) && !strcmp(path + n - (sizeof(suffix) - 1), suffix);
        napi_get_boolean(env, legacy, &result);
        return result;
    }
    int sandbox = playhouse_is_sandboxed(pid);
    int denied = sandbox < 0 || (sandbox && playhouse_sandbox_denies_file_create(pid, directory) != 0);
    if (napi_get_boolean(env, denied, &result) != napi_ok) return NULL;
    return result;
}

#endif
#include <errno.h>
#include <fcntl.h>

// POSIX record locks are released on close. JS serializes owners within this process.
static napi_value try_lock(napi_env env, napi_callback_info info) {
    napi_value arg, result;
    size_t count = 1;
    int32_t fd;
    struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET };
    if (napi_get_cb_info(env, info, &count, &arg, NULL, NULL) != napi_ok || !count ||
        napi_get_value_int32(env, arg, &fd) != napi_ok) {
        napi_throw_type_error(env, NULL, "Expected a file descriptor");
        return NULL;
    }
    int acquired = fcntl(fd, F_SETLK, &lock) == 0;
    if (!acquired && errno != EAGAIN && errno != EACCES) {
        napi_throw_error(env, NULL, "Repository allocation lock failed");
        return NULL;
    }
    napi_get_boolean(env, acquired, &result);
    return result;
}

NAPI_MODULE_INIT() {
    napi_value fn;
    if (napi_create_function(env, "restricted", NAPI_AUTO_LENGTH, restricted, NULL, &fn) != napi_ok) return NULL;
    napi_value lock;
    napi_create_function(env, "tryLock", NAPI_AUTO_LENGTH, try_lock, NULL, &lock);
    napi_set_named_property(env, fn, "tryLock", lock);
    return fn;
}

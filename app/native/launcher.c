// macOS requires a signable executable in Contents/MacOS. All commands,
// transport and app startup live in runtime/cli/index.cjs.
#include <mach-o/dyld.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
    char path[PATH_MAX], resolved[PATH_MAX], binary[PATH_MAX], script[PATH_MAX];
    uint32_t length = sizeof(path);
    if (_NSGetExecutablePath(path, &length) || !realpath(path, resolved)) return 69;
    if (setenv("PLAYHOUSE_CLI_EXECUTABLE", resolved, 1) || setenv("ELECTRON_RUN_AS_NODE", "1", 1)) return 69;
    char *leaf = strrchr(resolved, '/');
    if (!leaf) return 69;
    if (!strcmp(leaf + 1, "playhouse-daemon")) {
        if (argc != 2 || strcmp(argv[1], "--version")) return 64;
        argv[1] = "version";
    }
    *leaf = '\0';
    if (snprintf(binary, sizeof(binary), "%s/Playhouse", resolved) >= PATH_MAX ||
        snprintf(script, sizeof(script), "%s/../Resources/runtime/cli/index.cjs", resolved) >= PATH_MAX) return 69;
    char **args = calloc((size_t)argc + 2, sizeof(char *));
    if (!args) return 69;
    args[0] = binary;
    args[1] = script;
    for (int i = 1; i < argc; i++) args[i + 1] = argv[i];
    execv(binary, args);
    perror("Cannot launch Playhouse CLI");
    return 69;
}

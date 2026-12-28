#include <stdio.h>
#include <stdlib.h>

__attribute__((noinline)) static int leaf_crash(int code) {
    if (code == 42) {
        abort();
    }
    return code * 2;
}

__attribute__((noinline)) static int caller_frame(int x) {
    return leaf_crash(x) + 1;
}

int main(int argc, char **argv) {
    int code = (argc > 1) ? atoi(argv[1]) : 42;
    printf("result=%d\n", caller_frame(code));
    return 0;
}

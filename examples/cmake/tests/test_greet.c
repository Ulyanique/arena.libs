#include "greet.h"
#include <stdio.h>
#include <string.h>

int main(void) {
    const char *g = greet("test");
    if (strcmp(g, "hello, test") != 0) {
        fprintf(stderr, "unexpected greeting: %s\n", g);
        return 1;
    }
    return 0;
}

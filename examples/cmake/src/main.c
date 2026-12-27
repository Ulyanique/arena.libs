#include "greet.h"
#include <stdio.h>

int main(void) {
    printf("%s (built with CMake %s)\n", greet("arena"), CMAKE_VERSION_STRING);
    return 0;
}

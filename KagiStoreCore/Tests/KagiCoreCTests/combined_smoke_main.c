#include <stdio.h>

int core_smoke_main(void);
int native_smoke_main(void);

int main(void) {
    if (core_smoke_main()) return 1;
    if (native_smoke_main()) return 1;
    puts("Core + Native C smoke suite passed");
    return 0;
}

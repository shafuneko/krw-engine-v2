// Minimal jinsb Kernel.h mock for the host-side engine test.
#import <Foundation/Foundation.h>

int kernel_run(void (*hook)(void));
int fc_kread(uint64_t address, void *out, uint32_t size);
int fc_kernel_39bit(void);
uint64_t fc_strip(uint64_t pointer);
uint64_t fc_proc(void);
uint64_t fc_task(void);
int fc_kwrite64(const char *what, uint64_t address, uint64_t value, int live);
int kernel_selftest(void);

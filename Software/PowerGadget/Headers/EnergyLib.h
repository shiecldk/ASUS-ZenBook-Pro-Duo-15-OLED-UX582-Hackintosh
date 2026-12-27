// The older functions of Intel Power Gadget. ReadSample keeps the last two samples, and most functions work on those.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// What GetMsrFunc answers, and what GetPowerData then gives
#define MSR_FUNC_FREQ 0  // MHz
#define MSR_FUNC_POWER 1 // watts, joules, milliwatt-hours
#define MSR_FUNC_TEMP 2  // degrees Celsius, and 1 if the processor is slowing itself down because of the heat
#define MSR_FUNC_LIMIT 3 // watts

bool IntelEnergyLibInitialize(void);
void IntelEnergyLibShutdown(void);

bool GetNumNodes(int *nodes); // packages, always 1
bool GetNumMsrs(int *values);
bool GetMsrName(int value, char *name);
bool GetMsrFunc(int value, int *function);

bool ReadSample(void);
bool GetSysTime(void *time); // 64 bits: seconds since 1970 in the upper half, nanoseconds in the lower half
bool GetTimeInterval(double *seconds);
bool GetPowerData(int node, int value, double *result, int *count);
bool GetCpuUtilization(int node, int *percent);

// These read the present value.
bool GetIAFrequency(int node, int *mhz); // the mean of the last second or more
bool GetGTFrequency(int *mhz);
bool GetTemperature(int node, int *celsius);
bool GetGPUUtilization(float *percent);

bool GetBaseFrequency(int node, double *mhz);
bool GetGpuMaxFrequency(int *mhz);
bool GetTDP(int node, double *watts);
bool GetMaxTemperature(int node, int *celsius);
bool GetThresholds(int node, int *first, int *second); // temperatures at which the package raises an interrupt
bool IsGTAvailable(void);
bool IsDramEnergyAvailable(void);
bool IsPlatformEnergyAvailable(void);

bool StartLog(char *file); // both of these take a sample
bool StopLog(void);

// Without effect. The counters used here are always on, and any program reading registers by number is refused.
bool SetPollingPeriod(double seconds);
bool SetSAV(uint64_t value);
bool UsePMU(bool use);
bool ReservedFunc0(void *, void *, void *);
bool ReadMSR(int node, unsigned int address, uint64_t *value);

#ifdef __cplusplus
}
#endif

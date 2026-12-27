// The older functions as a C++ class. All objects share the same two samples.
#pragma once
#include <stdint.h>

#define MSR_FUNC_FREQ 0
#define MSR_FUNC_POWER 1
#define MSR_FUNC_TEMP 2
#define MSR_FUNC_LIMIT 3

class CIntelPowerGadgetLib {
public:
    CIntelPowerGadgetLib();
    ~CIntelPowerGadgetLib();
    bool IntelEnergyLibInitialize();
    bool GetNumNodes(int *nodes);
    bool GetNumMsrs(int *values);
    bool GetMsrName(int value, char *name);
    bool GetMsrFunc(int value, int *function);
    bool GetIAFrequency(int node, int *mhz);
    bool GetGTFrequency(int *mhz);
    bool GetGpuMaxFrequency(int *mhz);
    bool GetGPUUtilization(float *percent);
    bool GetTDP(int node, double *watts);
    bool GetMaxTemperature(int node, int *celsius);
    bool GetTemperature(int node, int *celsius);
    bool ReadSample();
    bool GetSysTime(void *time);
    bool GetTimeInterval(double *seconds);
    bool GetBaseFrequency(int node, double *mhz);
    bool GetPowerData(int node, int value, double *result, int *count);
    bool StartLog(char *file);
    bool StopLog();
    bool IsGTAvailable();
    bool IsPlatformEnergyAvailable();
    bool IsDramEnergyAvailable();
    bool GetCpuUtilization(int node, int *percent);
    char *GetLastError(); // always empty
    bool SetPollingPeriod(double seconds);
    bool SetSAV(uint64_t value);
    bool UsePMU(bool use);
};

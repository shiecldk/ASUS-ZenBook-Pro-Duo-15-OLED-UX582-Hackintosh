// The sample functions of Intel Power Gadget 3.7. All return false if they have no answer.
// The first sample must be older than the second. A sleep between them clears the counters, so there is no answer then.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef uint64_t PGSampleID;
typedef uint64_t PGLogID;

bool PG_Initialize(void);
bool PG_Shutdown(void); // also releases all samples and logs

// The processor. There is one package, number 0.
bool PG_GetNumPackages(int *packages);
bool PG_GetNumCores(int package, int *cores);
bool PG_IsGTAvailable(int package, bool *available); // the graphics unit
bool PG_IsIAEnergyAvailable(int package, bool *available); // the cores
bool PG_IsDRAMEnergyAvailable(int package, bool *available);
bool PG_IsPlatformEnergyAvailable(int package, bool *available); // always false, as in Intel's version
bool PG_UsePMU(int package, bool use); // has no effect: the counters used here are always on
bool PG_GetMaxTemperature(int package, uint8_t *celsius);
bool PG_GetIABaseFrequency(int package, double *mhz);
bool PG_GetIAMaxFrequency(int package, double *mhz);
bool PG_GetGTMaxFrequency(int package, double *mhz);
bool PG_GetTDP(int package, double *watts);

bool PG_ReadSample(int package, PGSampleID *sample);
bool PGSample_Release(PGSampleID sample);
bool PGSample_GetTime(PGSampleID sample, uint32_t *seconds, uint32_t *nanoseconds); // since 1970
bool PGSample_GetTimeInterval(PGSampleID first, PGSampleID second, double *seconds);

// Clocks in MHz, only counting the time in which a core was awake. No answer for a core that slept all the time.
bool PGSample_GetIAFrequency(PGSampleID first, PGSampleID second, double *mean, double *min, double *max);
bool PGSample_GetIACoreFrequency(PGSampleID first, PGSampleID second, int core, double *mean, double *min, double *max);
bool PGSample_GetIAFrequencyRequest(PGSampleID sample, double *mean, double *min, double *max);
bool PGSample_GetIACoreFrequencyRequest(PGSampleID sample, int core, double *mean, double *min, double *max);
bool PGSample_GetGTFrequency(PGSampleID sample, double *mhz); // 0 while the graphics unit sleeps
bool PGSample_GetGTFrequencyRequest(PGSampleID sample, double *mhz);

// The processor counts 262144 J before it starts again, 44 minutes at 100 W. Samples farther apart than that give too little.
bool PGSample_GetPackagePower(PGSampleID first, PGSampleID second, double *watts, double *joules);
bool PGSample_GetIAPower(PGSampleID first, PGSampleID second, double *watts, double *joules);
bool PGSample_GetDRAMPower(PGSampleID first, PGSampleID second, double *watts, double *joules);
bool PGSample_GetPlatformPower(PGSampleID first, PGSampleID second, double *watts, double *joules);
bool PGSample_GetTDP(PGSampleID sample, double *watts);

bool PGSample_GetPackageTemperature(PGSampleID sample, double *celsius);
bool PGSample_GetIATemperature(PGSampleID sample, double *mean, double *min, double *max);
bool PGSample_GetIACoreTemperature(PGSampleID sample, int core, double *mean, double *min, double *max);

// In percent of the time.
bool PGSample_GetIAUtilization(PGSampleID first, PGSampleID second, double *percent);
bool PGSample_GetIACoreUtilization(PGSampleID first, PGSampleID second, int core, double *percent);
bool PGSample_GetGTUtilization(PGSampleID sample, double *percent);

// A log is a CSV file with one row for each sample after the first. A sample may be released after it was added.
bool PG_StartLog(int package, char *file, PGLogID *log);
bool PGLog_AddSample(PGLogID log, PGSampleID sample);
bool PGLog_Stop(PGLogID log); // adds the totals and closes the file
bool PGLog_Release(PGLogID log);

#ifdef __cplusplus
}
#endif

// The library of Intel Power Gadget without Intel's driver, which let any program read and write registers and all memory.
// The kernel's power statistics (dgPowerStat in osfmk/i386/Diagnostics.c of Apple's xnu source) give every program the energy
// counters and the cycles of each thread. PanelFirmware adds a short list of registers, only for reading.
#include "Headers/EnergyLib.h"
#include "Headers/PowerGadgetLib.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <cpuid.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <time.h>
#include <x86intrin.h>

enum { MostThreads = 64 };
enum { Package, Cores, Graphics, Memory, Parts }; // in the kernel's order

// The property ProcessorRegisters. The README of PanelFirmware names the registers.
typedef struct {
    uint64_t target, heat, thresholds, design, limit, platform, secondLimit, graphicsLimits, graphicsClock, graphicsRequest, request;
    struct { uint64_t heat, request; } threads[MostThreads];
} Registers;

typedef struct {
    uint64_t time, awake, total; // ns since 1970, and since the start without and with sleep
    uint64_t ticks; // of the time stamp counter
    uint64_t units;
    uint32_t energy[Parts]; // these start again from 0 when they are full
    int threads;
    struct { uint64_t actual, nominal; } cycles[MostThreads]; // only counted while awake, the second at the rate of the ticks
    Registers registers; // all 0 without PanelFirmware
    double graphicsUse; // percent
} Sample;

typedef struct {
    FILE *file;
    PGSampleID last;
    double seconds, ticks, joules[Parts];
} Log;

static pthread_mutex_t lock = PTHREAD_RECURSIVE_MUTEX_INITIALIZER;
static CFMutableDictionaryRef samples, logs; // by number
static uint64_t numbers; // given out so far

static uint64_t add(CFMutableDictionaryRef *table, const void *item) {
    pthread_mutex_lock(&lock);
    if (!*table) *table = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    const uint64_t number = ++numbers;
    CFDictionarySetValue(*table, (const void *)number, item);
    pthread_mutex_unlock(&lock);
    return number;
}

static void *find(CFMutableDictionaryRef table, uint64_t number) {
    return table ? (void *)CFDictionaryGetValue(table, (const void *)number) : NULL;
}

static bool copy(PGSampleID number, Sample *sample) {
    pthread_mutex_lock(&lock);
    const Sample *found = find(samples, number);
    if (found) *sample = *found;
    pthread_mutex_unlock(&lock);
    return found;
}

static CFTypeRef property(const char *class, CFStringRef name) {
    const io_service_t driver = IOServiceGetMatchingService(MACH_PORT_NULL, IOServiceMatching(class));
    if (!driver) return NULL;
    CFTypeRef value = IORegistryEntryCreateCFProperty(driver, name, NULL, 0);
    IOObjectRelease(driver);
    return value;
}

static bool readRegisters(Registers *registers) {
    CFDataRef data = property("UX582PanelFirmware", CFSTR("ProcessorRegisters"));
    const bool ok = data && CFDataGetLength(data) == sizeof(*registers);
    if (ok) CFDataGetBytes(data, CFRangeMake(0, sizeof(*registers)), (UInt8 *)registers);
    if (data) CFRelease(data);
    return ok;
}

static bool readGraphicsUse(double *percent) {
    CFDictionaryRef statistics = property("IntelAccelerator", CFSTR("PerformanceStatistics"));
    CFNumberRef use = statistics ? CFDictionaryGetValue(statistics, CFSTR("Device Utilization %")) : NULL;
    const bool ok = use && CFNumberGetValue(use, kCFNumberDoubleType, percent);
    if (statistics) CFRelease(statistics);
    return ok;
}

// What the kernel answers: 64-bit numbers for the package, then a block for each thread.
static bool readCounters(Sample *sample) {
    enum { Units = 15, Energy = 16, Count = 51, First = 52, Block = 38 };
    uint64_t answer[First + MostThreads * Block];
    memset(sample, 0, sizeof(*sample));
    sample->time = clock_gettime_nsec_np(CLOCK_REALTIME);
    sample->awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    sample->total = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
    sample->ticks = __rdtsc();
    long result = 4 << 24 | 1; // the diagnostics call
    __asm__ volatile("syscall" : "+a"(result) : "D"(17L), "S"(answer) : "rcx", "rdx", "r8", "r9", "r10", "r11", "memory", "cc");
    if (result != 1) return false;
    sample->units = answer[Units];
    for (int i = 0; i < Parts; ++i) sample->energy[i] = (uint32_t)answer[Energy + i];
    sample->threads = (int)answer[Count];
    for (int i = 0; i < sample->threads; ++i) memcpy(&sample->cycles[i], answer + First + i * Block, sizeof(sample->cycles[i]));
    return true;
}

static int setting(const char *name) {
    int value = 0;
    size_t size = sizeof(value);
    sysctlbyname(name, &value, &size, NULL, 0);
    return value;
}
static int cores(void) { return setting("hw.physicalcpu_max"); }
static int threads(void) { return setting("hw.logicalcpu_max"); }
static int perCore(void) { return threads() / cores(); } // the threads of a core follow each other
static bool isCore(int core) { return core >= 0 && core < cores(); }

static double tickRate(void) { // MHz
    uint64_t rate = 0;
    size_t size = sizeof(rate);
    sysctlbyname("machdep.tsc.frequency", &rate, &size, NULL, 0);
    return rate / 1e6;
}

// Sleep clears the counters.
static bool sleptBetween(const Sample s[2]) {
    return (int64_t)(s[1].total - s[1].awake - (s[0].total - s[0].awake)) >= (int64_t)(100 * NSEC_PER_MSEC);
}

static bool copyPair(PGSampleID first, PGSampleID second, Sample s[2]) {
    return copy(first, &s[0]) && copy(second, &s[1]) && s[1].awake > s[0].awake && !sleptBetween(s);
}

// The mean clock of some threads, and the lowest and the highest of the groups they form.
static bool clocks(const Sample s[2], int from, int to, int group, double *mean, double *min, double *max) {
    const double rate = tickRate();
    double actual = 0, nominal = 0;
    *min = INFINITY;
    *max = 0;
    for (int i = from; i < to; i += group) {
        double a = 0, n = 0;
        for (int j = i; j < i + group; ++j) {
            a += s[1].cycles[j].actual - s[0].cycles[j].actual;
            n += s[1].cycles[j].nominal - s[0].cycles[j].nominal;
        }
        if (!n) continue;
        *min = fmin(*min, a / n * rate);
        *max = fmax(*max, a / n * rate);
        actual += a;
        nominal += n;
    }
    *mean = actual / nominal * rate;
    return nominal > 0;
}

static bool utilization(PGSampleID first, PGSampleID second, int from, int count, double *percent) {
    Sample s[2];
    if (!copyPair(first, second, s)) return false;
    double nominal = 0;
    for (int i = from; i < from + count; ++i) nominal += s[1].cycles[i].nominal - s[0].cycles[i].nominal;
    *percent = fmin(100, 100 * nominal / count / (s[1].ticks - s[0].ticks));
    return true;
}

static bool energy(PGSampleID first, PGSampleID second, int part, double *watts, double *joules) {
    Sample s[2];
    if (!copyPair(first, second, s)) return false;
    *joules = (double)(s[1].energy[part] - s[0].energy[part]) / (1 << (s[1].units >> 8 & 0x1F));
    *watts = *joules * NSEC_PER_SEC / (s[1].awake - s[0].awake);
    return true;
}

// The sensors count down from the highest temperature the processor allows.
static double celsius(const Registers *registers, uint64_t heat) {
    return heat >> 31 & 1 ? (double)(registers->target >> 16 & 0xFF) - (heat >> 16 & 0x7F) : NAN;
}
static double threadHeat(const Registers *registers, int thread) { return celsius(registers, registers->threads[thread].heat); }

// macOS asks for a clock, or for the highest one if it leaves the choice to the processor (IA32_HWP_REQUEST).
static double threadRequest(const Registers *registers, int thread) {
    const uint64_t value = registers->threads[thread].request;
    const int wanted = value >> 16 & 0xFF, highest = value >> 8 & 0xFF;
    return registers->request ? 100 * (registers->request == 0x774 && wanted ? wanted : highest) : NAN;
}

static bool spread(PGSampleID number, int from, int count, double value(const Registers *, int), double *mean, double *min, double *max) {
    Sample sample;
    if (!copy(number, &sample)) return false;
    double sum = 0;
    *min = INFINITY;
    *max = 0;
    for (int i = from; i < from + count; ++i) {
        const double one = value(&sample.registers, i);
        sum += one;
        *min = fmin(*min, one);
        *max = fmax(*max, one);
    }
    *mean = sum / count;
    return !isnan(sum);
}

static double inWatts(uint64_t units, uint64_t field) { return (double)(field & 0x7FFF) / (1 << (units & 0xF)); }
// There are two limits, and the processor follows the lower one.
static double powerLimit(const Sample *sample) {
    return fmin(inWatts(sample->units, sample->registers.limit), inWatts(sample->units, sample->registers.secondLimit));
}

bool PG_Initialize(void) {
    Sample sample;
    return readCounters(&sample);
}

static void freeSample(const void *number, const void *sample, void *context) {
    (void)number, (void)context;
    free((void *)sample);
}
static void stopLog(const void *number, const void *log, void *context) {
    (void)log, (void)context;
    PGLog_Stop((PGLogID)number);
    free((void *)log);
}
bool PG_Shutdown(void) {
    pthread_mutex_lock(&lock);
    if (logs) {
        CFDictionaryApplyFunction(logs, stopLog, NULL);
        CFDictionaryRemoveAllValues(logs);
    }
    if (samples) {
        CFDictionaryApplyFunction(samples, freeSample, NULL);
        CFDictionaryRemoveAllValues(samples);
    }
    pthread_mutex_unlock(&lock);
    return true;
}

bool PG_GetNumPackages(int *packages) {
    *packages = 1;
    return true;
}
bool PG_GetNumCores(int package, int *count) {
    *count = cores();
    return !package;
}
bool PG_IsGTAvailable(int package, bool *available) {
    int mhz;
    *available = GetGTFrequency(&mhz);
    return !package;
}
bool PG_IsIAEnergyAvailable(int package, bool *available) { return *available = !package; }
bool PG_IsDRAMEnergyAvailable(int package, bool *available) { return *available = !package; }
bool PG_IsPlatformEnergyAvailable(int package, bool *available) {
    *available = false;
    return !package;
}
bool PG_UsePMU(int package, bool use) {
    (void)use;
    return !package;
}
bool PG_GetMaxTemperature(int package, uint8_t *degrees) {
    Registers registers;
    if (package || !readRegisters(&registers)) return false;
    *degrees = registers.target >> 16 & 0xFF;
    return true;
}
// The processor's own data (CPUID, leaf 0x16).
static bool leaf(int package, double *base, double *max) {
    unsigned a, b, c, d;
    if (package || !__get_cpuid(0x16, &a, &b, &c, &d)) return false;
    *base = a & 0xFFFF;
    *max = b & 0xFFFF;
    return true;
}
bool PG_GetIABaseFrequency(int package, double *mhz) {
    double max;
    return leaf(package, mhz, &max);
}
bool PG_GetIAMaxFrequency(int package, double *mhz) {
    double base;
    return leaf(package, &base, mhz);
}
bool PG_GetGTMaxFrequency(int package, double *mhz) {
    Registers registers;
    if (package || !readRegisters(&registers)) return false;
    *mhz = 50 * (registers.graphicsLimits & 0xFF);
    return true;
}
bool PG_GetTDP(int package, double *watts) {
    Sample sample;
    if (package || !readCounters(&sample) || !readRegisters(&sample.registers)) return false;
    *watts = inWatts(sample.units, sample.registers.design);
    return true;
}

bool PG_ReadSample(int package, PGSampleID *number) {
    Sample *sample = package ? NULL : malloc(sizeof(*sample));
    if (!sample || !readCounters(sample)) {
        free(sample);
        return false;
    }
    readRegisters(&sample->registers);
    readGraphicsUse(&sample->graphicsUse);
    *number = add(&samples, sample);
    return true;
}
bool PGSample_Release(PGSampleID number) {
    pthread_mutex_lock(&lock);
    Sample *sample = find(samples, number);
    const bool known = sample;
    if (known) CFDictionaryRemoveValue(samples, (const void *)number);
    pthread_mutex_unlock(&lock);
    free(sample);
    return known;
}

bool PGSample_GetTime(PGSampleID number, uint32_t *seconds, uint32_t *nanoseconds) {
    Sample sample;
    if (!copy(number, &sample)) return false;
    *seconds = (uint32_t)(sample.time / NSEC_PER_SEC);
    *nanoseconds = sample.time % NSEC_PER_SEC;
    return true;
}
bool PGSample_GetTimeInterval(PGSampleID first, PGSampleID second, double *seconds) {
    Sample s[2];
    if (!copy(first, &s[0]) || !copy(second, &s[1]) || s[1].total <= s[0].total) return false;
    *seconds = (s[1].total - s[0].total) / 1e9;
    return true;
}

bool PGSample_GetIAFrequency(PGSampleID first, PGSampleID second, double *mean, double *min, double *max) {
    Sample s[2];
    return copyPair(first, second, s) && clocks(s, 0, s[1].threads, perCore(), mean, min, max);
}
bool PGSample_GetIACoreFrequency(PGSampleID first, PGSampleID second, int core, double *mean, double *min, double *max) {
    Sample s[2];
    return isCore(core) && copyPair(first, second, s) && clocks(s, core * perCore(), (core + 1) * perCore(), 1, mean, min, max);
}
bool PGSample_GetIAFrequencyRequest(PGSampleID sample, double *mean, double *min, double *max) {
    return spread(sample, 0, threads(), threadRequest, mean, min, max);
}
bool PGSample_GetIACoreFrequencyRequest(PGSampleID sample, int core, double *mean, double *min, double *max) {
    return isCore(core) && spread(sample, core * perCore(), perCore(), threadRequest, mean, min, max);
}
bool PGSample_GetGTFrequency(PGSampleID number, double *mhz) {
    Sample sample;
    if (!copy(number, &sample) || !sample.registers.graphicsLimits) return false;
    *mhz = (sample.registers.graphicsClock >> 17 & 0x1FF) * 50 / 3.0;
    return true;
}
bool PGSample_GetGTFrequencyRequest(PGSampleID number, double *mhz) {
    Sample sample;
    if (!copy(number, &sample) || !sample.registers.graphicsLimits) return false;
    *mhz = (sample.registers.graphicsRequest >> 23 & 0x1FF) * 50 / 3.0;
    return true;
}

bool PGSample_GetPackagePower(PGSampleID first, PGSampleID second, double *watts, double *joules) {
    return energy(first, second, Package, watts, joules);
}
bool PGSample_GetIAPower(PGSampleID first, PGSampleID second, double *watts, double *joules) {
    return energy(first, second, Cores, watts, joules);
}
bool PGSample_GetDRAMPower(PGSampleID first, PGSampleID second, double *watts, double *joules) {
    return energy(first, second, Memory, watts, joules);
}
bool PGSample_GetPlatformPower(PGSampleID first, PGSampleID second, double *watts, double *joules) {
    (void)first, (void)second, (void)watts, (void)joules;
    return false;
}
bool PGSample_GetTDP(PGSampleID number, double *watts) {
    Sample sample;
    if (!copy(number, &sample) || !sample.registers.design) return false;
    *watts = inWatts(sample.units, sample.registers.design);
    return true;
}

bool PGSample_GetPackageTemperature(PGSampleID number, double *degrees) {
    Sample sample;
    if (!copy(number, &sample)) return false;
    *degrees = celsius(&sample.registers, sample.registers.heat);
    return !isnan(*degrees);
}
bool PGSample_GetIATemperature(PGSampleID sample, double *mean, double *min, double *max) {
    return spread(sample, 0, threads(), threadHeat, mean, min, max);
}
bool PGSample_GetIACoreTemperature(PGSampleID sample, int core, double *mean, double *min, double *max) {
    return isCore(core) && spread(sample, core * perCore(), perCore(), threadHeat, mean, min, max);
}

bool PGSample_GetIAUtilization(PGSampleID first, PGSampleID second, double *percent) {
    return utilization(first, second, 0, threads(), percent);
}
bool PGSample_GetIACoreUtilization(PGSampleID first, PGSampleID second, int core, double *percent) {
    return isCore(core) && utilization(first, second, core * perCore(), perCore(), percent);
}
bool PGSample_GetGTUtilization(PGSampleID number, double *percent) {
    Sample sample;
    if (!copy(number, &sample)) return false;
    *percent = sample.graphicsUse;
    return true;
}

// The columns and their spelling are those of version 3.7.0, because programs read these files. The last four are added.
static const char Header[] =
    "\"System Time\",\"RDTSC\",\"Elapsed Time (sec)\",\"CPU Utilization(%)\",\"CPU Frequency_0(MHz)\",\"CPU Min Frequency_0(MHz)\","
    "\"CPU Max Frequency_0(MHz)\",\"CPU Requsted Frequency_0(MHz)\",\"Processor Power_0(Watt)\",\"Cumulative Processor Energy_0(Joules)\","
    "\"Cumulative Processor Energy_0(mWh)\",\"IA Power_0(Watt)\",\"Cumulative IA Energy_0(Joules)\",\"Cumulative IA Energy_0(mWh)\","
    "\"Package Temperature_0(C)\",\"Package Hot_0\",\"CPU Min Temperature_0(C)\",\"CPU Max Temperature_0(C)\",\"DRAM Power_0(Watt)\","
    "\"Cumulative DRAM Energy_0(Joules)\",\"Cumulative DRAM Energy_0(mWh)\",\"Package Power Limit_0(Watt)\",\"GT Frequency(MHz)\","
    "\"GT Requsted Frequency(MHz)\",\"GT Power_0(Watt)\",\"Cumulative GT Energy_0(Joules)\",\"Cumulative GT Energy_0(mWh)\","
    "\"GT Utilization(%)\"\n";

bool PG_StartLog(int package, char *file, PGLogID *number) {
    Log *log = package ? NULL : calloc(1, sizeof(*log));
    if (!log || !(log->file = fopen(file, "w"))) {
        free(log);
        return false;
    }
    fputs(Header, log->file);
    *number = add(&logs, log);
    return true;
}

static void writeRow(Log *log, PGSampleID number, const Sample *sample) {
    Sample last;
    double percent = 0, clock[3] = {0}, wanted[3] = {0}, heat = 0, core[3] = {0}, power[Parts], joules[Parts], gt = 0, gtWanted = 0;
    if (!copy(log->last, &last) || !PGSample_GetIAUtilization(log->last, number, &percent)) return; // the first one, or after sleep
    PGSample_GetIAFrequency(log->last, number, &clock[0], &clock[1], &clock[2]);
    PGSample_GetIAFrequencyRequest(number, &wanted[0], &wanted[1], &wanted[2]);
    PGSample_GetPackageTemperature(number, &heat);
    PGSample_GetIATemperature(number, &core[0], &core[1], &core[2]);
    PGSample_GetGTFrequency(number, &gt);
    PGSample_GetGTFrequencyRequest(number, &gtWanted);
    log->seconds += (sample->awake - last.awake) / 1e9;
    log->ticks += sample->ticks - last.ticks;
    for (int i = 0; i < Parts; ++i) {
        energy(log->last, number, i, &power[i], &joules[i]);
        log->joules[i] += joules[i];
    }
    const time_t second = sample->time / NSEC_PER_SEC;
    struct tm local;
    localtime_r(&second, &local);
    fprintf(log->file, "\"%02d:%02d:%02d:%03d\",\"%llu\",\"%8.3f\",\"%8.3f\",\"%5.0f\",\"%5.0f\",\"%5.0f\",\"%5.0f\",",
            local.tm_hour, local.tm_min, local.tm_sec, (int)(sample->time / NSEC_PER_MSEC % 1000), sample->ticks, log->seconds, percent,
            clock[0], clock[1], clock[2], wanted[0]);
    fprintf(log->file, "\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%3.0f\",\"%d\",\"%3.0f\",\"%3.0f\",",
            power[Package], log->joules[Package], log->joules[Package] / 3.6, power[Cores], log->joules[Cores], log->joules[Cores] / 3.6,
            heat, (int)(sample->registers.heat & 1), core[1], core[2]);
    fprintf(log->file, "\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%5.0f\",\"%5.0f\",\"%8.3f\",\"%8.3f\",\"%8.3f\",\"%8.3f\"\n",
            power[Memory], log->joules[Memory], log->joules[Memory] / 3.6, powerLimit(sample), gt, gtWanted,
            power[Graphics], log->joules[Graphics], log->joules[Graphics] / 3.6, sample->graphicsUse);
}

bool PGLog_AddSample(PGLogID number, PGSampleID added) {
    Sample *sample = malloc(sizeof(*sample)); // the caller may release its own
    pthread_mutex_lock(&lock);
    Log *log = find(logs, number);
    const bool ok = sample && log && log->file && copy(added, sample);
    if (ok) {
        writeRow(log, added, sample);
        PGSample_Release(log->last);
        log->last = add(&samples, sample);
    } else {
        free(sample);
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

bool PGLog_Stop(PGLogID number) {
    static const struct { int part; const char *energy, *power; } Totals[] = {
        { Package, "Package", "Package Power" }, { Cores, "IA", "Package IA" }, { Memory, "DRAM", "Package DRAM" },
        { Graphics, "GT", "Package GT" },
    };
    pthread_mutex_lock(&lock);
    Log *log = find(logs, number);
    bool ok = log && log->file;
    if (ok) {
        const double seconds = log->seconds ? log->seconds : 1; // a log without rows
        fprintf(log->file, "\r\n\"Total Elapsed Time (sec) = %.6f\"\n\"Measured RDTSC Frequency (GHz) = %.3f\"\n", log->seconds,
                log->ticks / seconds / 1e9);
        for (int i = 0; i < Parts; ++i) {
            const double joules = log->joules[Totals[i].part];
            fprintf(log->file, "\r\n\"Cumulative %s Energy_0 (Joules) = %.6f\"\n\"Cumulative %s Energy_0 (mWh) = %.6f\"\n"
                    "\"Average %s_0 (Watt) = %.6f\"\n", Totals[i].energy, joules, Totals[i].energy, joules / 3.6, Totals[i].power,
                    joules / seconds);
        }
        ok = !ferror(log->file);
        ok = !fclose(log->file) && ok;
        log->file = NULL;
        PGSample_Release(log->last);
    }
    pthread_mutex_unlock(&lock);
    return ok;
}

bool PGLog_Release(PGLogID number) {
    pthread_mutex_lock(&lock);
    Log *log = find(logs, number);
    const bool known = log;
    if (known) {
        PGLog_Stop(number);
        CFDictionaryRemoveValue(logs, (const void *)number);
        free(log);
    }
    pthread_mutex_unlock(&lock);
    return known;
}

// The older functions: the last two samples, one log, and the values GetPowerData knows.
static PGSampleID before, latest;
static PGLogID journal;
static const struct { const char *name; int function, part; } Values[] = {
    { "CPU Frequency", MSR_FUNC_FREQ, 0 }, { "Processor", MSR_FUNC_POWER, Package }, { "IA", MSR_FUNC_POWER, Cores },
    { "Package", MSR_FUNC_TEMP, 0 }, { "DRAM", MSR_FUNC_POWER, Memory }, { "GT", MSR_FUNC_POWER, Graphics },
    { "Package Power Limit", MSR_FUNC_LIMIT, 0 },
};
static const int ValueCount = sizeof(Values) / sizeof(*Values);

bool IntelEnergyLibInitialize(void) { return PG_Initialize(); }
void IntelEnergyLibShutdown(void) { PG_Shutdown(); }
bool GetNumNodes(int *nodes) { return PG_GetNumPackages(nodes); }
bool GetNumMsrs(int *values) {
    *values = ValueCount;
    return true;
}
bool GetMsrName(int value, char *name) {
    if (value < 0 || value >= ValueCount) return false;
    strcpy(name, Values[value].name);
    return true;
}
bool GetMsrFunc(int value, int *function) {
    if (value < 0 || value >= ValueCount) return false;
    *function = Values[value].function;
    return true;
}

bool ReadSample(void) {
    PGSampleID sample;
    if (!PG_ReadSample(0, &sample)) return false;
    pthread_mutex_lock(&lock);
    PGSample_Release(before);
    before = latest;
    latest = sample;
    PGLog_AddSample(journal, latest);
    pthread_mutex_unlock(&lock);
    return true;
}
bool GetSysTime(void *time) {
    uint32_t seconds, nanoseconds;
    if (!PGSample_GetTime(latest, &seconds, &nanoseconds)) return false;
    *(uint64_t *)time = (uint64_t)seconds << 32 | nanoseconds;
    return true;
}
bool GetTimeInterval(double *seconds) { return PGSample_GetTimeInterval(before, latest, seconds); }
bool GetPowerData(int node, int value, double *result, int *count) {
    double min, max;
    Sample sample;
    if (node || value < 0 || value >= ValueCount || !copy(latest, &sample)) return false;
    *count = 1;
    switch (Values[value].function) {
    case MSR_FUNC_FREQ:
        return PGSample_GetIAFrequency(before, latest, result, &min, &max);
    case MSR_FUNC_POWER:
        *count = 3;
        if (!energy(before, latest, Values[value].part, &result[0], &result[1])) return false;
        result[2] = result[1] / 3.6;
        return true;
    case MSR_FUNC_TEMP:
        *count = 2;
        result[1] = sample.registers.heat & 1;
        return PGSample_GetPackageTemperature(latest, result);
    default:
        *result = powerLimit(&sample);
        return *result > 0;
    }
}
bool GetCpuUtilization(int node, int *percent) {
    double result;
    if (node || !PGSample_GetIAUtilization(before, latest, &result)) return false;
    *percent = (int)lround(result);
    return true;
}

bool GetIAFrequency(int node, int *mhz) {
    (void)node; // conky passes the number of a thread
    static Sample s[2];
    static double mean;
    double min, max;
    pthread_mutex_lock(&lock);
    // Each reading wakes every thread, and iStat Menus asks six times a second.
    if (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - s[1].awake >= NSEC_PER_SEC) {
        s[0] = s[1];
        if (readCounters(&s[1])) {
            if (sleptBetween(s)) memset(s[0].cycles, 0, sizeof(s[0].cycles));
            clocks(s, 0, s[1].threads, perCore(), &mean, &min, &max);
        }
    }
    *mhz = (int)lround(mean);
    pthread_mutex_unlock(&lock);
    return *mhz > 0;
}
bool GetGTFrequency(int *mhz) {
    CFNumberRef clock = property("UX582PanelFirmware", CFSTR("GraphicsMHz"));
    const bool ok = clock && CFNumberGetValue(clock, kCFNumberIntType, mhz);
    if (clock) CFRelease(clock);
    return ok;
}
bool GetTemperature(int node, int *degrees) {
    Registers registers;
    const double now = !node && readRegisters(&registers) ? celsius(&registers, registers.heat) : NAN;
    if (!isnan(now)) *degrees = (int)now;
    return !isnan(now);
}
bool GetGPUUtilization(float *percent) {
    double use;
    if (!readGraphicsUse(&use)) return false;
    *percent = (float)use;
    return true;
}

bool GetBaseFrequency(int node, double *mhz) { return PG_GetIABaseFrequency(node, mhz); }
bool GetGpuMaxFrequency(int *mhz) {
    double max;
    if (!PG_GetGTMaxFrequency(0, &max)) return false;
    *mhz = (int)max;
    return true;
}
bool GetTDP(int node, double *watts) { return PG_GetTDP(node, watts); }
bool GetMaxTemperature(int node, int *degrees) {
    uint8_t max;
    if (!PG_GetMaxTemperature(node, &max)) return false;
    *degrees = max;
    return true;
}
bool GetThresholds(int node, int *first, int *second) {
    Registers registers;
    if (node || !readRegisters(&registers)) return false;
    const int max = registers.target >> 16 & 0xFF;
    *first = max - (int)(registers.thresholds >> 8 & 0x7F);
    *second = max - (int)(registers.thresholds >> 16 & 0x7F);
    return true;
}
bool IsGTAvailable(void) {
    bool available;
    return PG_IsGTAvailable(0, &available) && available;
}
bool IsDramEnergyAvailable(void) { return true; }
bool IsPlatformEnergyAvailable(void) { return false; }

bool StartLog(char *file) {
    PGLogID started;
    if (!PG_StartLog(0, file, &started)) return false;
    pthread_mutex_lock(&lock);
    PGLog_Release(journal);
    journal = started;
    const bool ok = ReadSample();
    pthread_mutex_unlock(&lock);
    return ok;
}
bool StopLog(void) {
    pthread_mutex_lock(&lock);
    ReadSample();
    const bool ok = PGLog_Stop(journal);
    PGLog_Release(journal);
    pthread_mutex_unlock(&lock);
    return ok;
}

bool SetPollingPeriod(double seconds) {
    (void)seconds;
    return true;
}
bool SetSAV(uint64_t value) {
    (void)value;
    return true;
}
bool UsePMU(bool use) { return PG_UsePMU(0, use); }
bool ReservedFunc0(void *a, void *b, void *c) {
    (void)a, (void)b, (void)c;
    return false;
}
bool ReadMSR(int node, unsigned int address, uint64_t *value) {
    (void)node, (void)address, (void)value;
    return false;
}

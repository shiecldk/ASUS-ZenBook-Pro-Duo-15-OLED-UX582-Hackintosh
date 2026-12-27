// Check the library on the laptop, idle and with all threads busy. It takes 5 seconds. Build it with:
// clang -o check check.c PowerGadget.c -framework IOKit -framework CoreFoundation
#undef NDEBUG
#include "Headers/EnergyLib.h"
#include "Headers/PowerGadgetLib.h"
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static volatile bool done;
static void *spin(void *unused) {
    while (!done) {}
    return unused;
}

// Everything two samples say, with the limits of an i9-10980HK.
static double report(PGSampleID a, PGSampleID b) {
    double mean, min, max, watts, joules, part, busy, value;
    assert(PGSample_GetTimeInterval(a, b, &value) && value > 0.9 && value < 3);
    assert(PGSample_GetPackagePower(a, b, &watts, &joules) && watts > 0.2 && watts < 200);
    printf("package %.2f W", watts);
    assert(PGSample_GetIAPower(a, b, &part, &joules) && part > 0 && part < watts);
    printf(", cores %.2f W", part);
    assert(PGSample_GetDRAMPower(a, b, &part, &joules) && part > 0 && part < 20);
    printf(", memory %.2f W", part);
    assert(!PGSample_GetPlatformPower(a, b, &part, &joules));
    assert(PGSample_GetIAFrequency(a, b, &mean, &min, &max) && min >= 700 && min <= mean && mean <= max && max <= 5400);
    printf("\nclock %.0f MHz, by core %.0f to %.0f", mean, min, max);
    assert(PGSample_GetIAFrequencyRequest(b, &mean, &min, &max) && min >= 400 && min <= mean && mean <= max && max <= 5300);
    printf(", requested %.0f", mean);
    assert(PGSample_GetIAUtilization(a, b, &busy) && busy > 0 && busy <= 100);
    printf(", busy %.1f%%\ncores:", busy);
    for (int core = 0; core < 8; ++core) {
        double clock = 0, use, celsius;
        PGSample_GetIACoreFrequency(a, b, core, &clock, &min, &max); // false if it slept all the time
        assert(PGSample_GetIACoreUtilization(a, b, core, &use) && use >= 0 && use <= 100);
        assert(PGSample_GetIACoreTemperature(b, core, &celsius, &min, &max) && celsius > 10 && celsius <= 100);
        assert(PGSample_GetIACoreFrequencyRequest(b, core, &value, &min, &max));
        printf(" %.0f MHz %.0f%% %.0f C,", clock, use, celsius);
    }
    assert(PGSample_GetPackageTemperature(b, &value) && value > 10 && value <= 100);
    assert(PGSample_GetIATemperature(b, &mean, &min, &max) && min <= mean && mean <= max);
    printf("\npackage %.0f C, cores %.0f to %.0f C", value, min, max);
    assert(PGSample_GetGTFrequency(b, &value) && value <= 1250 && PGSample_GetGTFrequencyRequest(b, &part) && part <= 1250);
    printf(", graphics %.0f MHz of %.0f requested", value, part);
    assert(PGSample_GetGTUtilization(b, &value) && value >= 0 && value <= 100);
    printf(", busy %.0f%%\n\n", value);
    return busy;
}

int main(void) {
    int packages, cores, node, count, value;
    bool yes;
    uint8_t hottest;
    double base, max, graphics, tdp, data[3];
    assert(PG_Initialize() && PG_GetNumPackages(&packages) && packages == 1 && PG_GetNumCores(0, &cores) && cores == 8);
    assert(PG_IsGTAvailable(0, &yes) && yes && PG_IsIAEnergyAvailable(0, &yes) && yes && PG_IsDRAMEnergyAvailable(0, &yes) && yes);
    assert(PG_IsPlatformEnergyAvailable(0, &yes) && !yes && !PG_GetTDP(1, &tdp));
    assert(PG_GetIABaseFrequency(0, &base) && PG_GetIAMaxFrequency(0, &max) && PG_GetGTMaxFrequency(0, &graphics) && PG_GetTDP(0, &tdp));
    assert(PG_GetMaxTemperature(0, &hottest) && hottest == 100 && max == 5300 && graphics == 1250 && tdp == 45);
    printf("%d cores, %.0f to %.0f MHz, graphics up to %.0f MHz, %.0f W, up to %d C\n\n", cores, base, max, graphics, tdp, hottest);

    PGSampleID a, b, c;
    assert(PG_ReadSample(0, &a) && !PG_ReadSample(1, &b));
    sleep(1);
    assert(PG_ReadSample(0, &b));
    report(a, b);
    pthread_t threads[16];
    for (int i = 0; i < 16; ++i) assert(!pthread_create(&threads[i], NULL, spin, NULL));
    assert(PG_ReadSample(0, &b));
    sleep(2);
    assert(PG_ReadSample(0, &c));
    done = true;
    assert(report(b, c) > 90);

    double x, y, z;
    assert(!PGSample_GetPackagePower(c, b, &x, &y) && !PGSample_GetTimeInterval(b, b, &x)); // the wrong way round
    assert(!PGSample_GetIACoreTemperature(b, 8, &x, &y, &z) && !PGSample_GetIACoreUtilization(b, c, -1, &x));
    char file[] = "/tmp/power.XXXXXX", line[2000];
    assert(mkstemp(file) >= 0);
    PGLogID log;
    assert(!PG_StartLog(0, "/no/such/folder", &log) && PG_StartLog(0, file, &log));
    assert(PGLog_AddSample(log, a) && PGLog_AddSample(log, b) && PGSample_Release(b) && PGLog_AddSample(log, c));
    assert(!PGSample_Release(b) && !PGSample_GetPackagePower(b, c, &x, &y) && !PGLog_AddSample(log, b));
    assert(PGLog_Stop(log) && !PGLog_Stop(log) && PGLog_Release(log) && !PGLog_Release(log));
    int lines = 0, columns[3] = {0};
    for (FILE *in = fopen(file, "r"); fgets(line, sizeof(line), in); ++lines) {
        for (char *at = line; lines < 3 && (at = strchr(at, ',')); ++at) ++columns[lines];
        if (lines == 3) assert(!strcmp(line, "\r\n"));
    }
    assert(lines == 3 + 3 + 4 * 4 && columns[0] == 27 && columns[1] == 27 && columns[2] == 27);
    unlink(file);
    assert(PG_Shutdown() && !PGSample_Release(a) && !PGSample_Release(c));

    // The older functions
    uint64_t time_;
    float use;
    assert(IntelEnergyLibInitialize() && GetNumNodes(&node) && node == 1 && GetNumMsrs(&count) && !GetSysTime(&time_));
    assert(ReadSample() && !GetPowerData(0, 1, data, &value));
    sleep(1);
    assert(ReadSample() && GetSysTime(&time_) && llabs((int64_t)(time_ >> 32) - time(NULL)) < 2 && GetTimeInterval(&x) && x > 0.9);
    for (int i = 0; i < count; ++i) {
        char name[1024];
        int function, results;
        assert(GetMsrName(i, name) && GetMsrFunc(i, &function) && GetPowerData(0, i, data, &results));
        printf("%s:", name);
        for (int j = 0; j < results; ++j) printf(" %.2f", data[j]);
        puts("");
    }
    assert(!GetMsrName(count, line) && !GetMsrFunc(-1, &value) && !GetPowerData(0, count, data, &value));
    assert(GetCpuUtilization(0, &value) && value >= 0 && value <= 100 && GetGPUUtilization(&use) && use >= 0 && use <= 100);
    assert(GetIAFrequency(1, &value) && value >= 700 && value <= 5400 && GetGTFrequency(&value) && value >= 0 && value <= 1250);
    assert(GetTemperature(0, &value) && value > 10 && value <= 100 && GetThresholds(0, &node, &value) && node <= 100 && value <= 100);
    assert(IsGTAvailable() && GetGpuMaxFrequency(&value) && value == 1250);
    assert(StartLog(file) && ReadSample() && StopLog() && !StopLog() && !unlink(file) && !ReadMSR(0, 0x10, &time_));
    puts("passed");
}

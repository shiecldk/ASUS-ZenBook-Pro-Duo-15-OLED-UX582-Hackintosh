// The older functions again, as the C++ class Intel offers beside them.
#include "Headers/EnergyLib.h"
#include "Headers/IntelPowerGadgetLib.h"

CIntelPowerGadgetLib::CIntelPowerGadgetLib() {}
CIntelPowerGadgetLib::~CIntelPowerGadgetLib() {}
bool CIntelPowerGadgetLib::IntelEnergyLibInitialize() { return ::IntelEnergyLibInitialize(); }
bool CIntelPowerGadgetLib::GetNumNodes(int *nodes) { return ::GetNumNodes(nodes); }
bool CIntelPowerGadgetLib::GetNumMsrs(int *values) { return ::GetNumMsrs(values); }
bool CIntelPowerGadgetLib::GetMsrName(int value, char *name) { return ::GetMsrName(value, name); }
bool CIntelPowerGadgetLib::GetMsrFunc(int value, int *function) { return ::GetMsrFunc(value, function); }
bool CIntelPowerGadgetLib::GetIAFrequency(int node, int *mhz) { return ::GetIAFrequency(node, mhz); }
bool CIntelPowerGadgetLib::GetGTFrequency(int *mhz) { return ::GetGTFrequency(mhz); }
bool CIntelPowerGadgetLib::GetGpuMaxFrequency(int *mhz) { return ::GetGpuMaxFrequency(mhz); }
bool CIntelPowerGadgetLib::GetGPUUtilization(float *percent) { return ::GetGPUUtilization(percent); }
bool CIntelPowerGadgetLib::GetTDP(int node, double *watts) { return ::GetTDP(node, watts); }
bool CIntelPowerGadgetLib::GetMaxTemperature(int node, int *celsius) { return ::GetMaxTemperature(node, celsius); }
bool CIntelPowerGadgetLib::GetTemperature(int node, int *celsius) { return ::GetTemperature(node, celsius); }
bool CIntelPowerGadgetLib::ReadSample() { return ::ReadSample(); }
bool CIntelPowerGadgetLib::GetSysTime(void *time) { return ::GetSysTime(time); }
bool CIntelPowerGadgetLib::GetTimeInterval(double *seconds) { return ::GetTimeInterval(seconds); }
bool CIntelPowerGadgetLib::GetBaseFrequency(int node, double *mhz) { return ::GetBaseFrequency(node, mhz); }
bool CIntelPowerGadgetLib::GetPowerData(int node, int value, double *result, int *count) {
    return ::GetPowerData(node, value, result, count);
}
bool CIntelPowerGadgetLib::StartLog(char *file) { return ::StartLog(file); }
bool CIntelPowerGadgetLib::StopLog() { return ::StopLog(); }
bool CIntelPowerGadgetLib::IsGTAvailable() { return ::IsGTAvailable(); }
bool CIntelPowerGadgetLib::IsPlatformEnergyAvailable() { return ::IsPlatformEnergyAvailable(); }
bool CIntelPowerGadgetLib::IsDramEnergyAvailable() { return ::IsDramEnergyAvailable(); }
bool CIntelPowerGadgetLib::GetCpuUtilization(int node, int *percent) { return ::GetCpuUtilization(node, percent); }
char *CIntelPowerGadgetLib::GetLastError() {
    static char none[1];
    return none;
}
bool CIntelPowerGadgetLib::SetPollingPeriod(double seconds) { return ::SetPollingPeriod(seconds); }
bool CIntelPowerGadgetLib::SetSAV(uint64_t value) { return ::SetSAV(value); }
bool CIntelPowerGadgetLib::UsePMU(bool use) { return ::UsePMU(use); }

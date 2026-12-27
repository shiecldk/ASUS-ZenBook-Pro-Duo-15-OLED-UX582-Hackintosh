#ifndef SP_PANEL_REGISTRY_H
#define SP_PANEL_REGISTRY_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Check two current CGDirectDisplayIDs against the observed Intel routes.
/// A positive result applies only to this call. Pairing and geometry remain
/// the caller's responsibility. Discard the result on reconfiguration.
bool SPHasIntegratedPair(uint32_t upper, uint32_t lower);

/// Check the same routes with one unrelated online output. The caller must
/// verify saved identities and repeat the entire inventory after this call.
bool SPHasIntegratedPairWithExternal(uint32_t upper, uint32_t lower, uint32_t external, bool active);

#ifdef __cplusplus
}
#endif

#endif

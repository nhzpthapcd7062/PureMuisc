#pragma once

#include <string>

#include "Shared/Json.h"

namespace pm {

struct WeapiPayload {
  std::string params;
  std::string encSecKey;
};

class NeteaseCrypto {
public:
  static WeapiPayload weapi(const Json& payload);
};

}  // namespace pm

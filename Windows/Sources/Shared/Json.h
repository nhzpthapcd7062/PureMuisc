#pragma once

#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <optional>
#include <string>
#include <string_view>
#include <variant>
#include <vector>

namespace pm {

struct Json {
  using Array = std::vector<Json>;
  using Object = std::vector<std::pair<std::string, Json>>;
  using Storage = std::variant<std::nullptr_t, bool, int64_t, double, std::string, Array, Object>;

  Storage value = nullptr;

  Json() = default;
  Json(std::nullptr_t) : value(nullptr) {}
  Json(bool b) : value(b) {}
  Json(int v) : value(static_cast<int64_t>(v)) {}
  Json(int64_t v) : value(v) {}
  Json(uint64_t v) : value(static_cast<int64_t>(v)) {}
  Json(double v) : value(v) {}
  Json(const char* s) : value(std::string(s)) {}
  Json(std::string s) : value(std::move(s)) {}
  Json(Array a) : value(std::move(a)) {}
  Json(Object o) : value(std::move(o)) {}

  static Json object() { return Json(Object{}); }
  static Json array() { return Json(Array{}); }

  bool isNull() const { return std::holds_alternative<std::nullptr_t>(value); }
  bool isBool() const { return std::holds_alternative<bool>(value); }
  bool isInt() const { return std::holds_alternative<int64_t>(value); }
  bool isDouble() const { return std::holds_alternative<double>(value); }
  bool isString() const { return std::holds_alternative<std::string>(value); }
  bool isArray() const { return std::holds_alternative<Array>(value); }
  bool isObject() const { return std::holds_alternative<Object>(value); }

  bool asBool(bool fallback = false) const {
    return isBool() ? std::get<bool>(value) : fallback;
  }

  int64_t asInt(int64_t fallback = 0) const {
    if (isInt()) return std::get<int64_t>(value);
    if (isDouble()) return static_cast<int64_t>(std::get<double>(value));
    return fallback;
  }

  double asDouble(double fallback = 0.0) const {
    if (isDouble()) return std::get<double>(value);
    if (isInt()) return static_cast<double>(std::get<int64_t>(value));
    return fallback;
  }

  const std::string& asString() const {
    static const std::string empty;
    return isString() ? std::get<std::string>(value) : empty;
  }

  const Array& asArray() const {
    static const Array empty;
    return isArray() ? std::get<Array>(value) : empty;
  }

  const Object& asObject() const {
    static const Object empty;
    return isObject() ? std::get<Object>(value) : empty;
  }

  const Json* find(std::string_view key) const {
    if (!isObject()) return nullptr;
    for (const auto& [k, v] : std::get<Object>(value)) {
      if (k == key) return &v;
    }
    return nullptr;
  }

  void set(std::string key, Json val) {
    if (!isObject()) value = Object{};
    auto& obj = std::get<Object>(value);
    for (auto& [k, v] : obj) {
      if (k == key) {
        v = std::move(val);
        return;
      }
    }
    obj.emplace_back(std::move(key), std::move(val));
  }

  void push(Json val) {
    if (!isArray()) value = Array{};
    std::get<Array>(value).push_back(std::move(val));
  }

  std::string dump() const {
    std::string out;
    out.reserve(128);
    dumpTo(out);
    return out;
  }

  static std::optional<Json> parse(std::string_view input) {
    size_t pos = 0;
    auto res = parseValue(input, pos, 0);
    if (!res) return std::nullopt;
    skipWs(input, pos);
    if (pos != input.size()) return std::nullopt;
    return res;
  }

private:
  static void escapeString(std::string& out, std::string_view s) {
    out.push_back('"');
    for (unsigned char c : s) {
      switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\b': out += "\\b"; break;
        case '\f': out += "\\f"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
          if (c < 0x20) {
            char buf[8];
            std::snprintf(buf, sizeof(buf), "\\u%04x", c);
            out += buf;
          } else {
            out.push_back(static_cast<char>(c));
          }
          break;
      }
    }
    out.push_back('"');
  }

  void dumpTo(std::string& out) const {
    if (isNull()) {
      out += "null";
    } else if (isBool()) {
      out += std::get<bool>(value) ? "true" : "false";
    } else if (isInt()) {
      char buf[32];
      auto [ptr, ec] = std::to_chars(buf, buf + sizeof(buf), std::get<int64_t>(value));
      out.append(buf, ptr);
    } else if (isDouble()) {
      double d = std::get<double>(value);
      if (!std::isfinite(d)) {
        out += "0";
      } else {
        char buf[64];
        std::snprintf(buf, sizeof(buf), "%.15g", d);
        out += buf;
      }
    } else if (isString()) {
      escapeString(out, std::get<std::string>(value));
    } else if (isArray()) {
      out.push_back('[');
      const auto& arr = std::get<Array>(value);
      for (size_t i = 0; i < arr.size(); ++i) {
        if (i > 0) out.push_back(',');
        arr[i].dumpTo(out);
      }
      out.push_back(']');
    } else if (isObject()) {
      out.push_back('{');
      const auto& obj = std::get<Object>(value);
      for (size_t i = 0; i < obj.size(); ++i) {
        if (i > 0) out.push_back(',');
        escapeString(out, obj[i].first);
        out.push_back(':');
        obj[i].second.dumpTo(out);
      }
      out.push_back('}');
    }
  }

  static void skipWs(std::string_view s, size_t& pos) {
    while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n')) {
      ++pos;
    }
  }

  static void appendUtf8(std::string& out, uint32_t cp) {
    if (cp <= 0x7F) {
      out.push_back(static_cast<char>(cp));
    } else if (cp <= 0x7FF) {
      out.push_back(static_cast<char>(0xC0 | (cp >> 6)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0xFFFF) {
      out.push_back(static_cast<char>(0xE0 | (cp >> 12)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp <= 0x10FFFF) {
      out.push_back(static_cast<char>(0xF0 | (cp >> 18)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out.push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  static bool parseHex4(std::string_view s, size_t& pos, uint32_t& out) {
    if (pos + 4 > s.size()) return false;
    uint32_t v = 0;
    for (int i = 0; i < 4; ++i) {
      char c = s[pos++];
      v <<= 4;
      if (c >= '0' && c <= '9') v |= static_cast<uint32_t>(c - '0');
      else if (c >= 'a' && c <= 'f') v |= static_cast<uint32_t>(c - 'a' + 10);
      else if (c >= 'A' && c <= 'F') v |= static_cast<uint32_t>(c - 'A' + 10);
      else return false;
    }
    out = v;
    return true;
  }

  static std::optional<std::string> parseString(std::string_view s, size_t& pos) {
    if (pos >= s.size() || s[pos] != '"') return std::nullopt;
    ++pos;
    std::string out;
    while (pos < s.size()) {
      char c = s[pos++];
      if (c == '"') return out;
      if (c != '\\') {
        out.push_back(c);
        continue;
      }
      if (pos >= s.size()) return std::nullopt;
      char esc = s[pos++];
      switch (esc) {
        case '"': out.push_back('"'); break;
        case '\\': out.push_back('\\'); break;
        case '/': out.push_back('/'); break;
        case 'b': out.push_back('\b'); break;
        case 'f': out.push_back('\f'); break;
        case 'n': out.push_back('\n'); break;
        case 'r': out.push_back('\r'); break;
        case 't': out.push_back('\t'); break;
        case 'u': {
          uint32_t cp = 0;
          if (!parseHex4(s, pos, cp)) return std::nullopt;
          if (cp >= 0xD800 && cp <= 0xDBFF && pos + 2 <= s.size() && s[pos] == '\\' && s[pos + 1] == 'u') {
            pos += 2;
            uint32_t low = 0;
            if (!parseHex4(s, pos, low)) return std::nullopt;
            if (low >= 0xDC00 && low <= 0xDFFF) {
              cp = 0x10000 + (((cp - 0xD800) << 10) | (low - 0xDC00));
            }
          }
          appendUtf8(out, cp);
          break;
        }
        default: return std::nullopt;
      }
    }
    return std::nullopt;
  }

  static std::optional<Json> parseNumber(std::string_view s, size_t& pos) {
    size_t start = pos;
    if (pos < s.size() && s[pos] == '-') ++pos;
    if (pos >= s.size()) return std::nullopt;
    if (s[pos] == '0') {
      ++pos;
    } else if (s[pos] >= '1' && s[pos] <= '9') {
      while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
    } else {
      return std::nullopt;
    }
    bool isFloat = false;
    if (pos < s.size() && s[pos] == '.') {
      isFloat = true;
      ++pos;
      if (pos >= s.size() || s[pos] < '0' || s[pos] > '9') return std::nullopt;
      while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
    }
    if (pos < s.size() && (s[pos] == 'e' || s[pos] == 'E')) {
      isFloat = true;
      ++pos;
      if (pos < s.size() && (s[pos] == '+' || s[pos] == '-')) ++pos;
      if (pos >= s.size() || s[pos] < '0' || s[pos] > '9') return std::nullopt;
      while (pos < s.size() && s[pos] >= '0' && s[pos] <= '9') ++pos;
    }
    std::string_view token = s.substr(start, pos - start);
    if (!isFloat) {
      int64_t iv = 0;
      auto [ptr, ec] = std::from_chars(token.data(), token.data() + token.size(), iv);
      if (ec == std::errc() && ptr == token.data() + token.size()) return Json(iv);
    }
    std::string tmp(token);
    char* end = nullptr;
    double dv = std::strtod(tmp.c_str(), &end);
    if (end != tmp.c_str() + tmp.size()) return std::nullopt;
    return Json(dv);
  }

  static std::optional<Json> parseValue(std::string_view s, size_t& pos, int depth) {
    if (depth > 64) return std::nullopt;
    skipWs(s, pos);
    if (pos >= s.size()) return std::nullopt;
    char c = s[pos];
    if (c == '"') {
      auto str = parseString(s, pos);
      return str ? std::optional<Json>(std::move(*str)) : std::nullopt;
    }
    if (c == '{') {
      ++pos;
      Object obj;
      skipWs(s, pos);
      if (pos < s.size() && s[pos] == '}') {
        ++pos;
        return Json(std::move(obj));
      }
      while (pos < s.size()) {
        skipWs(s, pos);
        auto key = parseString(s, pos);
        if (!key) return std::nullopt;
        skipWs(s, pos);
        if (pos >= s.size() || s[pos] != ':') return std::nullopt;
        ++pos;
        auto val = parseValue(s, pos, depth + 1);
        if (!val) return std::nullopt;
        obj.emplace_back(std::move(*key), std::move(*val));
        skipWs(s, pos);
        if (pos < s.size() && s[pos] == ',') {
          ++pos;
          continue;
        }
        if (pos < s.size() && s[pos] == '}') {
          ++pos;
          return Json(std::move(obj));
        }
        return std::nullopt;
      }
      return std::nullopt;
    }
    if (c == '[') {
      ++pos;
      Array arr;
      skipWs(s, pos);
      if (pos < s.size() && s[pos] == ']') {
        ++pos;
        return Json(std::move(arr));
      }
      while (pos < s.size()) {
        auto val = parseValue(s, pos, depth + 1);
        if (!val) return std::nullopt;
        arr.push_back(std::move(*val));
        skipWs(s, pos);
        if (pos < s.size() && s[pos] == ',') {
          ++pos;
          continue;
        }
        if (pos < s.size() && s[pos] == ']') {
          ++pos;
          return Json(std::move(arr));
        }
        return std::nullopt;
      }
      return std::nullopt;
    }
    if (s.substr(pos, 4) == "true") { pos += 4; return Json(true); }
    if (s.substr(pos, 5) == "false") { pos += 5; return Json(false); }
    if (s.substr(pos, 4) == "null") { pos += 4; return Json(nullptr); }
    return parseNumber(s, pos);
  }
};

}  // namespace pm

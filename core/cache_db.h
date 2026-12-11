#pragma once

#include <string>

// Lightweight SQLite3 disk cache for Crossfade Core.
// Caches lyrics, album/artist/playlist browse responses, and metadata by
// namespace + key with expiration timestamps so mobile navigation feels instant
// and preserves lyrics/metadata when offline.
namespace core_cache
{
bool init(const std::string &db_path, std::string &error);
void shutdown();
bool is_open();

bool get(const std::string &ns, const std::string &key, long long max_age_sec,
         std::string &value_out);
bool put(const std::string &ns, const std::string &key, const std::string &value);
void remove_ns(const std::string &ns);
void clear_all();
long long entry_count();
} // namespace core_cache

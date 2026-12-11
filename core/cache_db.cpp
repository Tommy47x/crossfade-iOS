#include "cache_db.h"

#include <sqlite3.h>

#include <ctime>
#include <mutex>

namespace core_cache
{
namespace
{
std::mutex g_db_mutex;
sqlite3 *g_db = nullptr;

long long now_sec()
{
    return static_cast<long long>(std::time(nullptr));
}
} // namespace

bool init(const std::string &db_path, std::string &error)
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (g_db)
    {
        sqlite3_close(g_db);
        g_db = nullptr;
    }

    const int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
    if (sqlite3_open_v2(db_path.c_str(), &g_db, flags, nullptr) != SQLITE_OK)
    {
        error = g_db ? sqlite3_errmsg(g_db) : "sqlite3_open_v2 failed";
        if (g_db)
        {
            sqlite3_close(g_db);
            g_db = nullptr;
        }
        return false;
    }

    char *errmsg = nullptr;
    const char *schema =
        "PRAGMA journal_mode=WAL;"
        "PRAGMA synchronous=NORMAL;"
        "CREATE TABLE IF NOT EXISTS kv_cache ("
        "  ns TEXT NOT NULL,"
        "  k TEXT NOT NULL,"
        "  v TEXT NOT NULL,"
        "  updated_at INTEGER NOT NULL,"
        "  PRIMARY KEY (ns, k)"
        ");";
    if (sqlite3_exec(g_db, schema, nullptr, nullptr, &errmsg) != SQLITE_OK)
    {
        error = errmsg ? errmsg : "schema init failed";
        if (errmsg)
            sqlite3_free(errmsg);
        sqlite3_close(g_db);
        g_db = nullptr;
        return false;
    }
    return true;
}

void shutdown()
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (g_db)
    {
        sqlite3_close(g_db);
        g_db = nullptr;
    }
}

bool is_open()
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    return g_db != nullptr;
}

bool get(const std::string &ns, const std::string &key, long long max_age_sec,
         std::string &value_out)
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (!g_db)
        return false;

    sqlite3_stmt *stmt = nullptr;
    const char *sql = "SELECT v, updated_at FROM kv_cache WHERE ns = ?1 AND k = ?2;";
    if (sqlite3_prepare_v2(g_db, sql, -1, &stmt, nullptr) != SQLITE_OK)
        return false;

    sqlite3_bind_text(stmt, 1, ns.c_str(), static_cast<int>(ns.size()), SQLITE_STATIC);
    sqlite3_bind_text(stmt, 2, key.c_str(), static_cast<int>(key.size()), SQLITE_STATIC);

    bool hit = false;
    if (sqlite3_step(stmt) == SQLITE_ROW)
    {
        const unsigned char *txt = sqlite3_column_text(stmt, 0);
        const int len = sqlite3_column_bytes(stmt, 0);
        const long long updated = sqlite3_column_int64(stmt, 1);
        if (txt && (max_age_sec <= 0 || (now_sec() - updated) <= max_age_sec))
        {
            value_out.assign(reinterpret_cast<const char *>(txt), static_cast<std::size_t>(len));
            hit = true;
        }
    }
    sqlite3_finalize(stmt);
    return hit;
}

bool put(const std::string &ns, const std::string &key, const std::string &value)
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (!g_db)
        return false;

    sqlite3_stmt *stmt = nullptr;
    const char *sql =
        "INSERT INTO kv_cache (ns, k, v, updated_at) VALUES (?1, ?2, ?3, ?4) "
        "ON CONFLICT(ns, k) DO UPDATE SET v = excluded.v, updated_at = excluded.updated_at;";
    if (sqlite3_prepare_v2(g_db, sql, -1, &stmt, nullptr) != SQLITE_OK)
        return false;

    sqlite3_bind_text(stmt, 1, ns.c_str(), static_cast<int>(ns.size()), SQLITE_STATIC);
    sqlite3_bind_text(stmt, 2, key.c_str(), static_cast<int>(key.size()), SQLITE_STATIC);
    sqlite3_bind_text(stmt, 3, value.c_str(), static_cast<int>(value.size()), SQLITE_STATIC);
    sqlite3_bind_int64(stmt, 4, now_sec());

    const bool ok = (sqlite3_step(stmt) == SQLITE_DONE);
    sqlite3_finalize(stmt);
    return ok;
}

void remove_ns(const std::string &ns)
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (!g_db)
        return;
    sqlite3_stmt *stmt = nullptr;
    if (sqlite3_prepare_v2(g_db, "DELETE FROM kv_cache WHERE ns = ?1;", -1, &stmt, nullptr) == SQLITE_OK)
    {
        sqlite3_bind_text(stmt, 1, ns.c_str(), static_cast<int>(ns.size()), SQLITE_STATIC);
        sqlite3_step(stmt);
        sqlite3_finalize(stmt);
    }
}

void clear_all()
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (!g_db)
        return;
    sqlite3_exec(g_db, "DELETE FROM kv_cache;", nullptr, nullptr, nullptr);
}

long long entry_count()
{
    std::lock_guard<std::mutex> lock(g_db_mutex);
    if (!g_db)
        return 0;
    sqlite3_stmt *stmt = nullptr;
    long long count = 0;
    if (sqlite3_prepare_v2(g_db, "SELECT COUNT(*) FROM kv_cache;", -1, &stmt, nullptr) == SQLITE_OK)
    {
        if (sqlite3_step(stmt) == SQLITE_ROW)
            count = sqlite3_column_int64(stmt, 0);
        sqlite3_finalize(stmt);
    }
    return count;
}
} // namespace core_cache

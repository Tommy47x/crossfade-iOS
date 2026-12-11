#pragma once

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <string_view>

// Dependency-free RFC 3174 SHA-1 implementation used solely to compute
// YouTube Music's SAPISIDHASH authentication header without requiring OpenSSL.
namespace native
{
namespace detail
{
inline std::uint32_t sha1_rol(std::uint32_t value, unsigned int bits)
{
    return (value << bits) | (value >> (32 - bits));
}

inline void sha1_transform(std::uint32_t state[5], const unsigned char block[64])
{
    std::uint32_t w[80];
    for (int i = 0; i < 16; ++i)
    {
        w[i] = (static_cast<std::uint32_t>(block[i * 4]) << 24) |
               (static_cast<std::uint32_t>(block[i * 4 + 1]) << 16) |
               (static_cast<std::uint32_t>(block[i * 4 + 2]) << 8) |
               (static_cast<std::uint32_t>(block[i * 4 + 3]));
    }
    for (int i = 16; i < 80; ++i)
        w[i] = sha1_rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);

    std::uint32_t a = state[0];
    std::uint32_t b = state[1];
    std::uint32_t c = state[2];
    std::uint32_t d = state[3];
    std::uint32_t e = state[4];

    for (int i = 0; i < 80; ++i)
    {
        std::uint32_t f = 0;
        std::uint32_t k = 0;
        if (i < 20)
        {
            f = (b & c) | ((~b) & d);
            k = 0x5A827999u;
        }
        else if (i < 40)
        {
            f = b ^ c ^ d;
            k = 0x6ED9EBA1u;
        }
        else if (i < 60)
        {
            f = (b & c) | (b & d) | (c & d);
            k = 0x8F1BBCDCu;
        }
        else
        {
            f = b ^ c ^ d;
            k = 0xCA62C1D6u;
        }
        const std::uint32_t temp = sha1_rol(a, 5) + f + e + k + w[i];
        e = d;
        d = c;
        c = sha1_rol(b, 30);
        b = a;
        a = temp;
    }

    state[0] += a;
    state[1] += b;
    state[2] += c;
    state[3] += d;
    state[4] += e;
}
} // namespace detail

inline std::string sha1_hex_portable(std::string_view input)
{
    std::uint32_t state[5] = {
        0x67452301u,
        0xEFCDAB89u,
        0x98BADCFEu,
        0x10325476u,
        0xC3D2E1F0u,
    };

    const auto *bytes = reinterpret_cast<const unsigned char *>(input.data());
    const std::size_t len = input.size();
    std::size_t offset = 0;
    while (offset + 64 <= len)
    {
        detail::sha1_transform(state, bytes + offset);
        offset += 64;
    }

    unsigned char tail[128];
    std::memset(tail, 0, sizeof(tail));
    const std::size_t rem = len - offset;
    if (rem > 0)
        std::memcpy(tail, bytes + offset, rem);
    tail[rem] = 0x80;

    const std::size_t total_blocks = (rem >= 56) ? 2 : 1;
    const std::uint64_t bit_len = static_cast<std::uint64_t>(len) * 8u;
    const std::size_t len_pos = total_blocks * 64 - 8;
    for (int i = 0; i < 8; ++i)
        tail[len_pos + i] = static_cast<unsigned char>((bit_len >> ((7 - i) * 8)) & 0xFFu);

    for (std::size_t b = 0; b < total_blocks; ++b)
        detail::sha1_transform(state, tail + b * 64);

    unsigned char digest[20];
    for (int i = 0; i < 5; ++i)
    {
        digest[i * 4] = static_cast<unsigned char>((state[i] >> 24) & 0xFFu);
        digest[i * 4 + 1] = static_cast<unsigned char>((state[i] >> 16) & 0xFFu);
        digest[i * 4 + 2] = static_cast<unsigned char>((state[i] >> 8) & 0xFFu);
        digest[i * 4 + 3] = static_cast<unsigned char>(state[i] & 0xFFu);
    }

    char hex[41];
    for (int i = 0; i < 20; ++i)
        std::snprintf(hex + i * 2, 3, "%02x", digest[i]);
    hex[40] = '\0';
    return std::string(hex, 40);
}
} // namespace native

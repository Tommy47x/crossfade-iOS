#include "http.h"

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>

#include <chrono>
#include <string>
#include <vector>

namespace native
{
namespace
{
constexpr NSUInteger kMaxResponseBytes = 16u * 1024u * 1024u;

bool has_header_ctl(const std::string &s)
{
    for (unsigned char c : s)
    {
        if (c == '\r' || c == '\n' || c == '\0')
            return true;
    }
    return false;
}

void merge_cookie_pair(std::string &jar, const std::string &name, const std::string &value)
{
    if (name.empty() || has_header_ctl(name) || has_header_ctl(value))
        return;
    const std::string prefix = name + "=";
    const std::string pair = prefix + value;

    std::vector<std::string> parts;
    std::size_t pos = 0;
    while (pos < jar.size())
    {
        const std::size_t end = jar.find("; ", pos);
        parts.push_back(jar.substr(pos, end == std::string::npos ? std::string::npos
                                                                 : end - pos));
        if (end == std::string::npos)
            break;
        pos = end + 2;
    }

    bool replaced = false;
    for (std::string &p : parts)
    {
        if (p.compare(0, prefix.size(), prefix) == 0)
        {
            p = pair;
            replaced = true;
        }
    }
    if (!replaced)
        parts.push_back(pair);

    jar.clear();
    for (std::size_t i = 0; i < parts.size(); ++i)
    {
        if (i)
            jar += "; ";
        jar += parts[i];
    }
}

NSURLSession *shared_session()
{
    static NSURLSession *session = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 25.0;
        cfg.timeoutIntervalForResource = 35.0;
        cfg.HTTPShouldSetCookies = NO;
        cfg.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return session;
}

HttpResult perform_request(const std::string &url,
                           NSString *method,
                           const std::string *json_body,
                           const std::vector<HttpHeader> &headers,
                           std::string &cookie_jar)
{
    HttpResult out;
    @autoreleasepool
    {
        NSString *urlStr = [NSString stringWithUTF8String:url.c_str()];
        NSURL *nsUrl = urlStr ? [NSURL URLWithString:urlStr] : nil;
        if (!nsUrl)
        {
            out.error = "bad url";
            return out;
        }

        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:nsUrl];
        req.HTTPMethod = method;
        req.HTTPShouldHandleCookies = NO;

        for (const HttpHeader &h : headers)
        {
            if (h.name.empty() || has_header_ctl(h.name) || has_header_ctl(h.value))
            {
                out.error = "invalid header";
                return out;
            }
            NSString *k = [NSString stringWithUTF8String:h.name.c_str()];
            NSString *v = [NSString stringWithUTF8String:h.value.c_str()];
            if (!k || !v)
            {
                out.error = "invalid header";
                return out;
            }
            [req setValue:v forHTTPHeaderField:k];
        }
        if (!cookie_jar.empty())
        {
            if (has_header_ctl(cookie_jar))
            {
                out.error = "invalid cookie";
                return out;
            }
            NSString *c = [NSString stringWithUTF8String:cookie_jar.c_str()];
            if (!c)
            {
                out.error = "invalid cookie";
                return out;
            }
            [req setValue:c forHTTPHeaderField:@"Cookie"];
        }
        if (json_body)
        {
            [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
            req.HTTPBody = [NSData dataWithBytes:json_body->data() length:json_body->size()];
        }

        const auto start = std::chrono::steady_clock::now();
        __block NSData *respData = nil;
        __block NSURLResponse *respObj = nil;
        __block NSError *respErr = nil;

        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        NSURLSessionDataTask *task =
            [shared_session() dataTaskWithRequest:req
                                completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
                                    respData = data;
                                    respObj = response;
                                    respErr = error;
                                    dispatch_semaphore_signal(sem);
                                }];
        [task resume];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);

        out.ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                     std::chrono::steady_clock::now() - start)
                     .count();

        if (respErr)
        {
            const char *desc = respErr.localizedDescription.UTF8String;
            out.error = std::string(method.UTF8String) + " failed: " +
                        (desc ? desc : "NSURLSession error");
            return out;
        }

        if ([respObj isKindOfClass:[NSHTTPURLResponse class]])
        {
            NSHTTPURLResponse *httpResp = (NSHTTPURLResponse *)respObj;
            out.status = (int)httpResp.statusCode;
            if (httpResp.expectedContentLength > (long long)kMaxResponseBytes)
            {
                out.error = "response too large";
                return out;
            }

            NSDictionary *rawHeaders = httpResp.allHeaderFields;
            NSMutableDictionary<NSString *, NSString *> *strHeaders =
                [NSMutableDictionary dictionaryWithCapacity:rawHeaders.count];
            for (id key in rawHeaders)
            {
                id val = rawHeaders[key];
                if ([key isKindOfClass:[NSString class]] && [val isKindOfClass:[NSString class]])
                    strHeaders[(NSString *)key] = (NSString *)val;
            }
            NSURL *cookieUrl = httpResp.URL ?: nsUrl;
            NSArray<NSHTTPCookie *> *cookies =
                [NSHTTPCookie cookiesWithResponseHeaderFields:strHeaders forURL:cookieUrl];
            for (NSHTTPCookie *cookie in cookies)
            {
                const char *cname = cookie.name.UTF8String;
                const char *cval = cookie.value.UTF8String;
                if (cname && cval)
                    merge_cookie_pair(cookie_jar, cname, cval);
            }
        }

        if (respData && respData.length > 0)
        {
            if (respData.length > kMaxResponseBytes)
            {
                out.error = "response too large";
                return out;
            }
            out.body.assign(static_cast<const char *>(respData.bytes), respData.length);
            out.bytes = out.body.size();
        }

        out.ok = (out.status > 0 && out.status < 400);
        if (!out.ok && out.error.empty())
            out.error = "HTTP " + std::to_string(out.status);
    }
    return out;
}
} // namespace

bool http_available()
{
    return true;
}

HttpResult http_get(const std::string &url, const std::vector<HttpHeader> &headers,
                    std::string &cookie_jar)
{
    return perform_request(url, @"GET", nullptr, headers, cookie_jar);
}

HttpResult http_post_json(const std::string &url, const std::string &body,
                          const std::vector<HttpHeader> &headers,
                          std::string &cookie_jar)
{
    return perform_request(url, @"POST", &body, headers, cookie_jar);
}
} // namespace native

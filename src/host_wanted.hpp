#pragma once
#include <string>
#include <unordered_map>
#include <vector>

// One #include that a file has
struct VfsIncReq {
    bool is_quoted;
    bool is_next;
    bool pre_def;
    std::string rel;
};

// Files that `#include MACRO` has asked for, by the file that does so. Such a request stays for all later compilations.
struct WantedFiles {
    std::unordered_map<std::string, std::vector<VfsIncReq>> by_file;
    bool again = false;   // the last compilation has stopped because of a new one
    static WantedFiles& get() { static WantedFiles w; return w; }
    bool add(const std::string& from, const VfsIncReq& r) {
        std::vector<VfsIncReq>& v = by_file[from];
        for (const VfsIncReq& o : v) if (o.is_quoted == r.is_quoted && o.is_next == r.is_next && o.rel == r.rel) return false;
        v.push_back(r);
        return true;
    }
};

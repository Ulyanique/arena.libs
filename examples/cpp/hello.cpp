// Minimal C++ smoke test: STL, iostream, exceptions, threads-free.
#include <algorithm>
#include <iostream>
#include <numeric>
#include <string>
#include <vector>

int main() {
    std::vector<int> v(10);
    std::iota(v.begin(), v.end(), 1);
    std::reverse(v.begin(), v.end());
    std::cout << "C++ works, __cplusplus=" << __cplusplus
              << ", sum=" << std::accumulate(v.begin(), v.end(), 0)
              << ", first=" << v.front() << std::endl;
    return v.size() == 10 ? 0 : 1;
}

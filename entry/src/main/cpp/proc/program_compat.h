#pragma once
#include <string>

namespace winehua {

inline std::string ProcessImageName(std::string image) {
    if (image.size() >= 2 && image.front() == '"' && image.back() == '"')
        image = image.substr(1, image.size() - 2);
    const auto slash = image.find_last_of("/\\");
    if (slash != std::string::npos) image.erase(0, slash + 1);
    for (char& c : image) if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    return image;
}

inline std::string ProcessImageName(int argc, char* const argv[]) {
    if (argc <= 0 || !argv || !argv[0]) return {};
    auto image = ProcessImageName(argv[0]);
    if (image == "wine" || image == "wine64")
        image = argc > 1 && argv[1] ? ProcessImageName(argv[1]) : "";
    return image;
}

} // namespace winehua

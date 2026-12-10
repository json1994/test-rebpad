#include "QrCode.h"

#include <QPainter>
#include <array>
#include <cstdint>
#include <limits>
#include <vector>

namespace {

struct VersionSpecM {
    int version;
    int size;
    int totalCodewords;
    int eccPerBlock;
    int numBlocks;
    int dataCodewords;
    int alignCoord;  // 0 for version 1, single coordinate for versions 2..6
};

// ISO/IEC 18004 Table 9 for Error Correction Level M (Versions 1..6)
// Every version 1..6 at ECC Level M has uniform block sizes!
constexpr std::array<VersionSpecM, 6> kVersionSpecsM {{
    {1, 21,  26, 10, 1,  16,  0},
    {2, 25,  44, 16, 1,  28, 18},
    {3, 29,  70, 26, 1,  44, 22},
    {4, 33, 100, 18, 2,  64, 26},
    {5, 37, 134, 24, 2,  86, 30},
    {6, 41, 172, 16, 4, 108, 34},
}};

uint8_t gfMul(uint8_t x, uint8_t y) {
    uint8_t r = 0;
    for (int i = 7; i >= 0; --i) {
        r = static_cast<uint8_t>((r << 1) ^ ((r >> 7) * 0x1D));
        if ((y >> i) & 1) {
            r ^= x;
        }
    }
    return r;
}

std::vector<uint8_t> rsGeneratorPoly(int degree) {
    std::vector<uint8_t> poly(degree, 0);
    poly[degree - 1] = 1;
    uint8_t root = 1;
    for (int i = 0; i < degree; ++i) {
        for (int j = 0; j < degree; ++j) {
            poly[j] = gfMul(poly[j], root);
            if (j + 1 < degree) {
                poly[j] ^= poly[j + 1];
            }
        }
        root = gfMul(root, 0x02);
    }
    return poly;
}

std::vector<uint8_t> rsComputeRemainder(const std::vector<uint8_t> &data, int degree) {
    const auto gen = rsGeneratorPoly(degree);
    std::vector<uint8_t> rem(degree, 0);
    for (uint8_t b : data) {
        const uint8_t factor = b ^ rem[0];
        rem.erase(rem.begin());
        rem.push_back(0);
        for (int i = 0; i < degree; ++i) {
            rem[i] ^= gfMul(gen[i], factor);
        }
    }
    return rem;
}

void appendBits(std::vector<uint8_t> &bits, uint32_t value, int len) {
    for (int i = len - 1; i >= 0; --i) {
        bits.push_back(static_cast<uint8_t>((value >> i) & 1U));
    }
}

int computeFormatBits(int eccFormatBits, int mask) {
    const int data = (eccFormatBits << 3) | mask;
    int rem = data;
    for (int i = 0; i < 10; ++i) {
        rem = (rem << 1) ^ ((rem >> 9) * 0x537);
    }
    return ((data << 10) | rem) ^ 0x5412;
}

class QrBuilder {
public:
    explicit QrBuilder(const VersionSpecM &spec)
        : spec_(spec),
          size_(spec.size),
          modules_(static_cast<size_t>(size_ * size_), 0),
          isFunc_(static_cast<size_t>(size_ * size_), 0) {
        drawFunctionPatterns();
    }

    void placeDataBits(const std::vector<uint8_t> &codewords) {
        size_t bitIdx = 0;
        const size_t totalBits = codewords.size() * 8;
        for (int right = size_ - 1; right >= 1; right -= 2) {
            if (right == 6) {
                right = 5;  // Skip vertical timing pattern column
            }
            for (int vert = 0; vert < size_; ++vert) {
                for (int j = 0; j < 2; ++j) {
                    const int x = right - j;
                    const bool upward = (((right + 1) & 2) == 0);
                    const int y = upward ? (size_ - 1 - vert) : vert;
                    if (!isFunc_[idx(x, y)] && bitIdx < totalBits) {
                        const bool dark = ((codewords[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1U) != 0;
                        modules_[idx(x, y)] = dark ? 1 : 0;
                        ++bitIdx;
                    }
                }
            }
        }
    }

    std::vector<uint8_t> applyBestMask() {
        int bestMask = 0;
        int bestPenalty = std::numeric_limits<int>::max();
        std::vector<uint8_t> bestModules;

        for (int mask = 0; mask < 8; ++mask) {
            auto candidate = modules_;
            for (int y = 0; y < size_; ++y) {
                for (int x = 0; x < size_; ++x) {
                    if (!isFunc_[idx(x, y)] && maskInvert(mask, x, y)) {
                        candidate[idx(x, y)] ^= 1;
                    }
                }
            }
            drawFormatBits(candidate, mask);
            const int penalty = evaluatePenalty(candidate);
            if (penalty < bestPenalty) {
                bestPenalty = penalty;
                bestMask = mask;
                bestModules = std::move(candidate);
            }
        }
        (void)bestMask;
        return bestModules;
    }

private:
    size_t idx(int x, int y) const { return static_cast<size_t>(y * size_ + x); }

    void setFunc(int x, int y, bool dark) {
        modules_[idx(x, y)] = dark ? 1 : 0;
        isFunc_[idx(x, y)] = 1;
    }

    void drawFinder(int cx, int cy) {
        for (int dy = -4; dy <= 4; ++dy) {
            for (int dx = -4; dx <= 4; ++dx) {
                const int x = cx + dx;
                const int y = cy + dy;
                if (x < 0 || x >= size_ || y < 0 || y >= size_) {
                    continue;
                }
                const int dist = std::max(std::abs(dx), std::abs(dy));
                setFunc(x, y, dist != 2 && dist != 4);
            }
        }
    }

    void drawAlignment(int cx, int cy) {
        for (int dy = -2; dy <= 2; ++dy) {
            for (int dx = -2; dx <= 2; ++dx) {
                const int dist = std::max(std::abs(dx), std::abs(dy));
                setFunc(cx + dx, cy + dy, dist != 1);
            }
        }
    }

    void drawFunctionPatterns() {
        // Timing patterns
        for (int i = 0; i < size_; ++i) {
            setFunc(6, i, (i % 2) == 0);
            setFunc(i, 6, (i % 2) == 0);
        }
        // 3 Finder patterns + separators
        drawFinder(3, 3);
        drawFinder(size_ - 4, 3);
        drawFinder(3, size_ - 4);
        // Alignment pattern (Versions 2..6 have a single alignment pattern at (alignCoord, alignCoord))
        if (spec_.alignCoord > 0) {
            drawAlignment(spec_.alignCoord, spec_.alignCoord);
        }
        // Reserve format information areas (filled properly per mask later)
        drawFormatBits(modules_, 0);
        // Dark module
        setFunc(8, size_ - 8, true);
    }

    void drawFormatBits(std::vector<uint8_t> &grid, int mask) {
        // ECC Level M format indicator bits = 0 (00)
        const int bits = computeFormatBits(0, mask);
        for (int i = 0; i <= 5; ++i) {
            setGridFunc(grid, 8, i, ((bits >> i) & 1) != 0);
        }
        setGridFunc(grid, 8, 7, ((bits >> 6) & 1) != 0);
        setGridFunc(grid, 8, 8, ((bits >> 7) & 1) != 0);
        setGridFunc(grid, 7, 8, ((bits >> 8) & 1) != 0);
        for (int i = 9; i < 15; ++i) {
            setGridFunc(grid, 14 - i, 8, ((bits >> i) & 1) != 0);
        }
        for (int i = 0; i < 8; ++i) {
            setGridFunc(grid, size_ - 1 - i, 8, ((bits >> i) & 1) != 0);
        }
        for (int i = 8; i < 15; ++i) {
            setGridFunc(grid, 8, size_ - 15 + i, ((bits >> i) & 1) != 0);
        }
        setGridFunc(grid, 8, size_ - 8, true);
    }

    void setGridFunc(std::vector<uint8_t> &grid, int x, int y, bool dark) {
        grid[idx(x, y)] = dark ? 1 : 0;
        isFunc_[idx(x, y)] = 1;
    }

    static bool maskInvert(int mask, int x, int y) {
        switch (mask) {
            case 0: return ((x + y) % 2) == 0;
            case 1: return (y % 2) == 0;
            case 2: return (x % 3) == 0;
            case 3: return ((x + y) % 3) == 0;
            case 4: return (((x / 3) + (y / 2)) % 2) == 0;
            case 5: return (((x * y) % 2) + ((x * y) % 3)) == 0;
            case 6: return ((((x * y) % 2) + ((x * y) % 3)) % 2) == 0;
            case 7: return ((((x + y) % 2) + ((x * y) % 3)) % 2) == 0;
            default: return false;
        }
    }

    int evaluatePenalty(const std::vector<uint8_t> &grid) const {
        int penalty = 0;
        // Rule 1: runs of 5+ identical modules in rows and columns
        for (int y = 0; y < size_; ++y) {
            uint8_t color = grid[idx(0, y)];
            int run = 1;
            for (int x = 1; x < size_; ++x) {
                const uint8_t c = grid[idx(x, y)];
                if (c == color) {
                    ++run;
                    if (run == 5) penalty += 3;
                    else if (run > 5) penalty += 1;
                } else {
                    color = c;
                    run = 1;
                }
            }
        }
        for (int x = 0; x < size_; ++x) {
            uint8_t color = grid[idx(x, 0)];
            int run = 1;
            for (int y = 1; y < size_; ++y) {
                const uint8_t c = grid[idx(x, y)];
                if (c == color) {
                    ++run;
                    if (run == 5) penalty += 3;
                    else if (run > 5) penalty += 1;
                } else {
                    color = c;
                    run = 1;
                }
            }
        }
        // Rule 2: 2x2 blocks of same color
        for (int y = 0; y < size_ - 1; ++y) {
            for (int x = 0; x < size_ - 1; ++x) {
                const uint8_t c = grid[idx(x, y)];
                if (c == grid[idx(x + 1, y)] && c == grid[idx(x, y + 1)] && c == grid[idx(x + 1, y + 1)]) {
                    penalty += 3;
                }
            }
        }
        // Rule 4: balance of dark modules
        int dark = 0;
        for (uint8_t v : grid) dark += v;
        const int total = size_ * size_;
        const int k = std::abs(dark * 20 - total * 10) / total;
        penalty += k * 10;
        return penalty;
    }

    const VersionSpecM &spec_;
    int size_;
    std::vector<uint8_t> modules_;
    std::vector<uint8_t> isFunc_;
};

}  // namespace

QrCode QrCode::encodeText(const QString &text) {
    const QByteArray bytes = text.toUtf8();
    const int byteLen = static_cast<int>(bytes.size());

    // Select smallest Version 1..6 (ECC Level M) that fits 4-bit mode + 8-bit count + payload
    const VersionSpecM *chosen = nullptr;
    for (const auto &spec : kVersionSpecsM) {
        const int requiredBits = 4 + 8 + byteLen * 8;
        if (requiredBits <= spec.dataCodewords * 8) {
            chosen = &spec;
            break;
        }
    }
    if (!chosen) {
        return {};
    }

    // Build bit stream: Byte mode (0100) + 8-bit length + bytes + terminator + pad bytes
    std::vector<uint8_t> bits;
    bits.reserve(static_cast<size_t>(chosen->dataCodewords * 8));
    appendBits(bits, 0b0100, 4);
    appendBits(bits, static_cast<uint32_t>(byteLen), 8);
    for (int i = 0; i < byteLen; ++i) {
        appendBits(bits, static_cast<uint8_t>(bytes[i]), 8);
    }

    const int capacityBits = chosen->dataCodewords * 8;
    const int terminatorLen = std::min(4, capacityBits - static_cast<int>(bits.size()));
    appendBits(bits, 0, terminatorLen);
    while ((bits.size() % 8) != 0) {
        bits.push_back(0);
    }

    std::vector<uint8_t> dataCw;
    dataCw.reserve(static_cast<size_t>(chosen->dataCodewords));
    for (size_t i = 0; i < bits.size(); i += 8) {
        uint8_t b = 0;
        for (int j = 0; j < 8; ++j) {
            b = static_cast<uint8_t>((b << 1) | bits[i + j]);
        }
        dataCw.push_back(b);
    }
    uint8_t padByte = 0xEC;
    while (static_cast<int>(dataCw.size()) < chosen->dataCodewords) {
        dataCw.push_back(padByte);
        padByte = (padByte == 0xEC) ? 0x11 : 0xEC;
    }

    // Split into uniform blocks, compute Reed-Solomon ECC, and interleave
    const int blockDataLen = chosen->dataCodewords / chosen->numBlocks;
    std::vector<std::vector<uint8_t>> dataBlocks(chosen->numBlocks);
    std::vector<std::vector<uint8_t>> eccBlocks(chosen->numBlocks);
    for (int b = 0; b < chosen->numBlocks; ++b) {
        dataBlocks[b].assign(
            dataCw.begin() + b * blockDataLen,
            dataCw.begin() + (b + 1) * blockDataLen
        );
        eccBlocks[b] = rsComputeRemainder(dataBlocks[b], chosen->eccPerBlock);
    }

    std::vector<uint8_t> finalCw;
    finalCw.reserve(static_cast<size_t>(chosen->totalCodewords));
    for (int i = 0; i < blockDataLen; ++i) {
        for (int b = 0; b < chosen->numBlocks; ++b) {
            finalCw.push_back(dataBlocks[b][i]);
        }
    }
    for (int i = 0; i < chosen->eccPerBlock; ++i) {
        for (int b = 0; b < chosen->numBlocks; ++b) {
            finalCw.push_back(eccBlocks[b][i]);
        }
    }

    QrBuilder builder(*chosen);
    builder.placeDataBits(finalCw);

    QrCode result;
    result.size_ = chosen->size;
    result.modules_ = builder.applyBestMask();
    return result;
}

bool QrCode::module(int x, int y) const {
    if (x < 0 || x >= size_ || y < 0 || y >= size_) {
        return false;
    }
    return modules_[static_cast<size_t>(y * size_ + x)] != 0;
}

QImage QrCode::toImage(int pixelSize, int quietZoneModules) const {
    if (!isValid()) {
        return {};
    }
    const int totalModules = size_ + quietZoneModules * 2;
    const int scale = std::max(2, pixelSize / totalModules);
    const int imgDim = totalModules * scale;

    QImage img(imgDim, imgDim, QImage::Format_RGB32);
    img.fill(Qt::white);

    QPainter painter(&img);
    painter.setPen(Qt::NoPen);
    painter.setBrush(Qt::black);
    for (int y = 0; y < size_; ++y) {
        for (int x = 0; x < size_; ++x) {
            if (module(x, y)) {
                painter.drawRect((x + quietZoneModules) * scale, (y + quietZoneModules) * scale, scale, scale);
            }
        }
    }
    return img;
}

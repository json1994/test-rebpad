#pragma once

#include <QImage>
#include <QString>
#include <vector>

/// Minimal, self-contained ISO/IEC 18004 QR Code encoder (Byte mode, ECC Level M, Versions 1..6).
class QrCode {
public:
    static QrCode encodeText(const QString &text);

    bool isValid() const { return size_ > 0; }
    int size() const { return size_; }
    bool module(int x, int y) const;

    /// Renders a crisp QR code QImage with a quiet zone (in modules) and scale factor.
    QImage toImage(int pixelSize = 240, int quietZoneModules = 4) const;

private:
    int size_ = 0;
    std::vector<uint8_t> modules_;
};

#pragma once

#include <QObject>
#include <QProcess>
#include <QString>
#include <QStringList>
#include <QTimer>
#include <QVector>

struct PairedDeviceInfo {
    QString name;
    QString uuid;
    bool enabled = true;
};

struct LanAddressOption {
    QString label;
    QString ip;
};

class HostController : public QObject {
    Q_OBJECT

public:
    explicit HostController(QObject *parent = nullptr);
    ~HostController() override;

    bool isRunning() const;
    QString hostBinaryPath() const { return hostBinaryPath_; }
    QString presetPinFilePath() const { return presetPinFilePath_; }
    QString hostName() const;

    bool presetPinEnabled() const { return presetPinEnabled_; }
    QString presetPin() const { return presetPin_; }
    QString ch9329Status() const { return ch9329Status_; }
    bool ch9329Active() const { return ch9329Active_; }

    QVector<LanAddressOption> lanAddresses() const;
    QVector<PairedDeviceInfo> pairedDevices() const;

    QString buildPairingUri(const QString &ip) const;

public slots:
    void startHost();
    void stopHost();
    void restartHost();

    void setPresetPin(bool enabled, const QString &pin);
    QString regenerateRandomPin();
    void refreshPairedDevices();

signals:
    void runningChanged(bool running);
    void ch9329StatusChanged(bool active, const QString &statusText);
    void presetPinChanged(bool enabled, const QString &pin);
    void pairedDevicesChanged(const QVector<PairedDeviceInfo> &devices);
    void logLineReceived(const QString &line, bool highlight);
    void statusBanner(const QString &message, bool isError);

private slots:
    void onProcessStarted();
    void onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus);
    void onProcessOutput();
    void onProcessError(QProcess::ProcessError error);

private:
    QString resolveConfigDir() const;
    QString resolveSunshineStateFile() const;
    QString findHostBinary() const;
    void ensureMacOsAssetsSynced() const;
    void loadOrInitPresetPin();
    bool savePresetPinFile() const;
    void parseHostOutputLine(const QString &line);
    bool isPortListening(quint16 port) const;

    QProcess *process_ = nullptr;
    QString hostBinaryPath_;
    QString presetPinFilePath_;
    bool presetPinEnabled_ = true;
    QString presetPin_;
    bool ch9329Active_ = false;
    QString ch9329Status_ = QStringLiteral("等待主机启动检测...");
    bool restartPending_ = false;
};

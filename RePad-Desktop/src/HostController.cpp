#include "HostController.h"

#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHostAddress>
#include <QHostInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkInterface>
#include <QProcessEnvironment>
#include <QRandomGenerator>
#include <QSaveFile>
#include <QStandardPaths>
#include <QTcpSocket>
#include <QUrl>
#include <QUrlQuery>

#include <algorithm>
#ifdef Q_OS_UNIX
#include <csignal>
#endif

HostController::HostController(QObject *parent)
    : QObject(parent),
      process_(new QProcess(this)) {
    const QString cfgDir = resolveConfigDir();
    QDir().mkpath(cfgDir);
    presetPinFilePath_ = QDir(cfgDir).filePath(QStringLiteral("preset_pin.json"));
    hostBinaryPath_ = findHostBinary();
    loadOrInitPresetPin();

    process_->setProcessChannelMode(QProcess::MergedChannels);
    connect(process_, &QProcess::started, this, &HostController::onProcessStarted);
    connect(process_, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished),
            this, &HostController::onProcessFinished);
    connect(process_, &QProcess::readyReadStandardOutput, this, &HostController::onProcessOutput);
    connect(process_, &QProcess::errorOccurred, this, &HostController::onProcessError);
}

HostController::~HostController() {
    if (isRunning()) {
        stopHost();
        process_->waitForFinished(3000);
    }
}

bool HostController::isRunning() const {
    return process_->state() != QProcess::NotRunning;
}

QString HostController::hostName() const {
    QString name = QHostInfo::localHostName();
    if (name.endsWith(QStringLiteral(".local"), Qt::CaseInsensitive)) {
        name.chop(6);
    }
    return name.isEmpty() ? QStringLiteral("RePad-Host") : name;
}

QString HostController::resolveConfigDir() const {
#ifdef Q_OS_WIN
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
    return base.isEmpty() ? QDir::home().filePath(QStringLiteral("AppData/Roaming/RePad")) : base;
#else
    return QDir::home().filePath(QStringLiteral(".config/repad"));
#endif
}

QString HostController::resolveSunshineStateFile() const {
#ifdef Q_OS_WIN
    const QString programData = qEnvironmentVariable("ProgramFiles");
    QStringList candidates;
    if (!hostBinaryPath_.isEmpty()) {
        const QDir hostDir = QFileInfo(hostBinaryPath_).dir();
        candidates << hostDir.filePath(QStringLiteral("config/sunshine_state.json"));
        candidates << hostDir.filePath(QStringLiteral("sunshine_state.json"));
    }
    candidates << QDir::home().filePath(QStringLiteral(".config/sunshine/sunshine_state.json"));
    if (!programData.isEmpty()) {
        candidates << QDir(programData).filePath(QStringLiteral("Sunshine/config/sunshine_state.json"));
    }
    for (const QString &p : candidates) {
        if (QFileInfo::exists(p)) {
            return p;
        }
    }
    return candidates.first();
#else
    return QDir::home().filePath(QStringLiteral(".config/sunshine/sunshine_state.json"));
#endif
}

QString HostController::findHostBinary() const {
    const QString envOverride = qEnvironmentVariable("REPAD_HOST_BIN");
    if (!envOverride.isEmpty() && QFileInfo::exists(envOverride)) {
        return envOverride;
    }

    const QString appDir = QCoreApplication::applicationDirPath();
    QStringList candidates;
#ifdef Q_OS_MACOS
    // Inside packaged bundle or sibling RePad-Host/build directory during development
    candidates << QDir(appDir).filePath(QStringLiteral("../Resources/Sunshine.app/Contents/MacOS/Sunshine"));
    candidates << QDir(appDir).filePath(QStringLiteral("Sunshine.app/Contents/MacOS/Sunshine"));
    QDir probe(appDir);
    for (int i = 0; i < 6; ++i) {
        candidates << probe.filePath(QStringLiteral("RePad-Host/build/Sunshine.app/Contents/MacOS/Sunshine"));
        if (!probe.cdUp()) {
            break;
        }
    }
#elif defined(Q_OS_WIN)
    candidates << QDir(appDir).filePath(QStringLiteral("sunshine.exe"));
    candidates << QDir(appDir).filePath(QStringLiteral("host/sunshine.exe"));
    QDir probe(appDir);
    for (int i = 0; i < 5; ++i) {
        candidates << probe.filePath(QStringLiteral("RePad-Host/build/sunshine.exe"));
        candidates << probe.filePath(QStringLiteral("RePad-Host/build/Release/sunshine.exe"));
        if (!probe.cdUp()) {
            break;
        }
    }
#else
    candidates << QDir(appDir).filePath(QStringLiteral("sunshine"));
    QDir probe(appDir);
    for (int i = 0; i < 5; ++i) {
        candidates << probe.filePath(QStringLiteral("RePad-Host/build/sunshine"));
        if (!probe.cdUp()) {
            break;
        }
    }
#endif

    for (const QString &path : candidates) {
        const QFileInfo fi(path);
        if (fi.exists() && fi.isExecutable()) {
            return fi.canonicalFilePath();
        }
    }
    return {};
}

void HostController::ensureMacOsAssetsSynced() const {
#ifdef Q_OS_MACOS
    if (hostBinaryPath_.isEmpty()) {
        return;
    }
    const QDir macosDir = QFileInfo(hostBinaryPath_).dir();
    const QString dstAssetsDir = macosDir.filePath(QStringLiteral("../Resources/assets"));
    const QString dstAppsJson = QDir(dstAssetsDir).filePath(QStringLiteral("apps.json"));
    if (QFileInfo::exists(dstAppsJson)) {
        return;
    }
    // Look for RePad-Host/src_assets/macos/assets/apps.json relative to build dir
    QDir repoRoot = macosDir;
    for (int i = 0; i < 5; ++i) {
        const QString srcAppsJson = repoRoot.filePath(QStringLiteral("src_assets/macos/assets/apps.json"));
        if (QFileInfo::exists(srcAppsJson)) {
            QDir().mkpath(dstAssetsDir);
            QFile::copy(srcAppsJson, dstAppsJson);
            break;
        }
        if (!repoRoot.cdUp()) {
            break;
        }
    }
#endif
}

void HostController::loadOrInitPresetPin() {
    QFile f(presetPinFilePath_);
    if (f.open(QIODevice::ReadOnly)) {
        const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
        if (doc.isObject()) {
            const QJsonObject obj = doc.object();
            const QString savedPin = obj.value(QStringLiteral("pin")).toString();
            const bool valid = savedPin.size() == 4 &&
                std::all_of(savedPin.begin(), savedPin.end(), [](QChar c) { return c.isDigit(); });
            if (valid) {
                presetPinEnabled_ = obj.value(QStringLiteral("enabled")).toBool(true);
                presetPin_ = savedPin;
                return;
            }
        }
    }

    presetPinEnabled_ = true;
    presetPin_ = QString::asprintf("%04u", QRandomGenerator::global()->bounded(10000U));
    savePresetPinFile();
}

bool HostController::savePresetPinFile() const {
    QJsonObject obj;
    obj.insert(QStringLiteral("enabled"), presetPinEnabled_);
    obj.insert(QStringLiteral("pin"), presetPin_);

    QSaveFile sf(presetPinFilePath_);
    if (!sf.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        return false;
    }
    sf.write(QJsonDocument(obj).toJson(QJsonDocument::Indented));
    return sf.commit();
}

bool HostController::isPortListening(quint16 port) const {
    QTcpSocket sock;
    sock.connectToHost(QHostAddress::LocalHost, port);
    if (sock.waitForConnected(120)) {
        sock.disconnectFromHost();
        return true;
    }
    return false;
}

QVector<LanAddressOption> HostController::lanAddresses() const {
    QVector<LanAddressOption> primary;
    QVector<LanAddressOption> secondary;

    const auto interfaces = QNetworkInterface::allInterfaces();
    for (const QNetworkInterface &iface : interfaces) {
        const auto flags = iface.flags();
        if (!flags.testFlag(QNetworkInterface::IsUp) ||
            !flags.testFlag(QNetworkInterface::IsRunning) ||
            flags.testFlag(QNetworkInterface::IsLoopBack)) {
            continue;
        }
        const QString name = iface.name();
        const bool isVirtual = name.startsWith(QStringLiteral("utun")) ||
                               name.startsWith(QStringLiteral("awdl")) ||
                               name.startsWith(QStringLiteral("llw")) ||
                               name.startsWith(QStringLiteral("bridge")) ||
                               name.startsWith(QStringLiteral("docker")) ||
                               name.startsWith(QStringLiteral("vmnet"));

        for (const QNetworkAddressEntry &entry : iface.addressEntries()) {
            const QHostAddress ip = entry.ip();
            if (ip.protocol() != QAbstractSocket::IPv4Protocol) {
                continue;
            }
            const QString ipStr = ip.toString();
            if (ipStr.startsWith(QStringLiteral("169.254."))) {
                continue;
            }
            const LanAddressOption opt {
                QStringLiteral("%1 (%2)").arg(ipStr, iface.humanReadableName()),
                ipStr,
            };
            if (!isVirtual && (ipStr.startsWith(QStringLiteral("192.168.")) ||
                               ipStr.startsWith(QStringLiteral("10.")) ||
                               ipStr.startsWith(QStringLiteral("172.")))) {
                primary.push_back(opt);
            } else {
                secondary.push_back(opt);
            }
        }
    }

    QVector<LanAddressOption> all = primary;
    all.append(secondary);
    if (all.isEmpty()) {
        all.push_back({QStringLiteral("127.0.0.1 (本机)"), QStringLiteral("127.0.0.1")});
    }
    return all;
}

QVector<PairedDeviceInfo> HostController::pairedDevices() const {
    QVector<PairedDeviceInfo> list;
    QFile f(resolveSunshineStateFile());
    if (!f.open(QIODevice::ReadOnly)) {
        return list;
    }
    const QJsonDocument doc = QJsonDocument::fromJson(f.readAll());
    if (!doc.isObject()) {
        return list;
    }
    const QJsonObject root = doc.object().value(QStringLiteral("root")).toObject();
    const QJsonArray devices = root.value(QStringLiteral("named_devices")).toArray();
    for (const QJsonValue &val : devices) {
        const QJsonObject d = val.toObject();
        PairedDeviceInfo info;
        info.name = d.value(QStringLiteral("name")).toString(QStringLiteral("未命名设备"));
        info.uuid = d.value(QStringLiteral("uuid")).toString();
        info.enabled = d.value(QStringLiteral("enabled")).toBool(true);
        list.push_back(info);
    }
    return list;
}

QString HostController::buildPairingUri(const QString &ip) const {
    QUrl url;
    url.setScheme(QStringLiteral("repad"));
    url.setHost(QStringLiteral("pair"));

    QUrlQuery q;
    q.addQueryItem(QStringLiteral("host"), ip);
    q.addQueryItem(QStringLiteral("port"), QStringLiteral("47989"));
    if (presetPinEnabled_) {
        q.addQueryItem(QStringLiteral("pin"), presetPin_);
    }
    q.addQueryItem(QStringLiteral("name"), hostName().left(24));
    url.setQuery(q);
    return url.toString(QUrl::FullyEncoded);
}

void HostController::startHost() {
    if (isRunning()) {
        return;
    }
    if (hostBinaryPath_.isEmpty()) {
        hostBinaryPath_ = findHostBinary();
    }
    if (hostBinaryPath_.isEmpty()) {
        emit statusBanner(QStringLiteral("未找到 RePad-Host 可执行文件，请先编译 RePad-Host"), true);
        return;
    }
    if (isPortListening(47989)) {
        emit statusBanner(QStringLiteral("端口 47989 已被占用：请先在终端按 Ctrl+C 停止旧的 Sunshine 进程后再启动"), true);
        return;
    }

    ensureMacOsAssetsSynced();
    savePresetPinFile();

    ch9329Active_ = false;
    ch9329Status_ = QStringLiteral("正在初始化输入引擎...");
    emit ch9329StatusChanged(false, ch9329Status_);

    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert(QStringLiteral("REPAD_CH9329_PORT"), QStringLiteral("auto"));
    env.insert(QStringLiteral("REPAD_CH9329_BAUD"), QStringLiteral("115200"));
    env.insert(QStringLiteral("REPAD_CH9329_WAIT_ACK"), QStringLiteral("1"));
    env.insert(QStringLiteral("REPAD_PRESET_PIN_FILE"), presetPinFilePath_);

    process_->setProcessEnvironment(env);
    process_->setWorkingDirectory(QFileInfo(hostBinaryPath_).absolutePath());
    process_->start(hostBinaryPath_, {});
    emit logLineReceived(QStringLiteral("[RePad Desktop] 启动主机引擎: %1").arg(hostBinaryPath_), true);
}

void HostController::stopHost() {
    if (!isRunning()) {
        return;
    }
    emit logLineReceived(QStringLiteral("[RePad Desktop] 正在优雅停止主机引擎（释放所有键鼠状态）..."), true);
#ifdef Q_OS_UNIX
    const qint64 pid = process_->processId();
    if (pid > 0) {
        ::kill(static_cast<pid_t>(pid), SIGINT);
    } else {
        process_->terminate();
    }
#else
    process_->terminate();
#endif
    QTimer::singleShot(3500, this, [this]() {
        if (process_->state() != QProcess::NotRunning) {
            process_->kill();
        }
    });
}

void HostController::restartHost() {
    if (!isRunning()) {
        startHost();
        return;
    }
    restartPending_ = true;
    stopHost();
}

void HostController::setPresetPin(bool enabled, const QString &pin) {
    const bool valid = pin.size() == 4 &&
        std::all_of(pin.begin(), pin.end(), [](QChar c) { return c.isDigit(); });
    if (!valid) {
        emit statusBanner(QStringLiteral("预设 PIN 必须是 4 位纯数字"), true);
        return;
    }

    presetPinEnabled_ = enabled;
    presetPin_ = pin;
    if (!savePresetPinFile()) {
        emit statusBanner(QStringLiteral("保存预设 PIN 配置失败"), true);
        return;
    }
    emit presetPinChanged(presetPinEnabled_, presetPin_);
    emit logLineReceived(
        QStringLiteral("[RePad Desktop] 预设 PIN 已更新：状态=%1（即时生效，无需重启主机）")
            .arg(presetPinEnabled_ ? QStringLiteral("已开启") : QStringLiteral("已关闭")),
        true
    );
}

QString HostController::regenerateRandomPin() {
    const QString next = QString::asprintf("%04u", QRandomGenerator::global()->bounded(10000U));
    setPresetPin(presetPinEnabled_, next);
    return next;
}

void HostController::refreshPairedDevices() {
    emit pairedDevicesChanged(pairedDevices());
}

void HostController::onProcessStarted() {
    emit runningChanged(true);
    emit statusBanner(QStringLiteral("RePad-Host 已启动，手机扫码或输入预设 PIN 即可直连"), false);
    refreshPairedDevices();
}

void HostController::onProcessFinished(int exitCode, QProcess::ExitStatus exitStatus) {
    emit runningChanged(false);
    ch9329Active_ = false;
    ch9329Status_ = QStringLiteral("主机未运行");
    emit ch9329StatusChanged(false, ch9329Status_);
    emit logLineReceived(
        QStringLiteral("[RePad Desktop] 主机已停止 (exitCode=%1, status=%2)")
            .arg(exitCode)
            .arg(exitStatus == QProcess::NormalExit ? QStringLiteral("Normal") : QStringLiteral("Crash")),
        exitCode != 0
    );

    if (restartPending_) {
        restartPending_ = false;
        QTimer::singleShot(300, this, &HostController::startHost);
    }
}

void HostController::onProcessOutput() {
    const QByteArray raw = process_->readAllStandardOutput();
    const QString text = QString::fromUtf8(raw);
    const QStringList lines = text.split(QLatin1Char('\n'), Qt::SkipEmptyParts);
    for (const QString &line : lines) {
        parseHostOutputLine(line.trimmed());
    }
}

void HostController::onProcessError(QProcess::ProcessError error) {
    emit statusBanner(QStringLiteral("主机进程错误 (code=%1)").arg(static_cast<int>(error)), true);
}

void HostController::parseHostOutputLine(const QString &line) {
    if (line.isEmpty()) {
        return;
    }

    bool highlight = false;
    if (line.contains(QStringLiteral("[RePad CH9329]"))) {
        highlight = true;
        if (line.contains(QStringLiteral("Active on "))) {
            ch9329Active_ = true;
            const int idx = line.indexOf(QStringLiteral("Active on "));
            ch9329Status_ = QStringLiteral("硬件 HID 已就绪 · %1").arg(line.mid(idx + 10));
            emit ch9329StatusChanged(true, ch9329Status_);
        } else if (line.contains(QStringLiteral("not detected")) || line.contains(QStringLiteral("Failed"))) {
            ch9329Active_ = false;
            ch9329Status_ = QStringLiteral("未检测到 CH9329F（自动使用软件键鼠输入）");
            emit ch9329StatusChanged(false, ch9329Status_);
        }
    } else if (line.contains(QStringLiteral("[RePad Pair]"))) {
        highlight = true;
        if (line.contains(QStringLiteral("succeeded"))) {
            emit statusBanner(QStringLiteral("新设备通过预设 PIN 配对成功！"), false);
            QTimer::singleShot(400, this, &HostController::refreshPairedDevices);
        } else if (line.contains(QStringLiteral("locking preset PIN"))) {
            emit statusBanner(QStringLiteral("安全警报：连续 5 次配对失败，预设 PIN 已自动锁定 60 秒"), true);
        }
    } else if (line.contains(QStringLiteral("CLIENT CONNECTED")) ||
               line.contains(QStringLiteral("CLIENT DISCONNECTED")) ||
               line.contains(QStringLiteral("Configuration UI available"))) {
        highlight = true;
        if (!ch9329Active_ && line.contains(QStringLiteral("Configuration UI available"))) {
            ch9329Status_ = QStringLiteral("未检测到 CH9329F（当前为软件键鼠输入）");
            emit ch9329StatusChanged(false, ch9329Status_);
        }
    }

    emit logLineReceived(line, highlight);
}

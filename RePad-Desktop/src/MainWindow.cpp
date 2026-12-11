#include "MainWindow.h"
#include "QrCode.h"

#include <QApplication>
#include <QClipboard>
#include <QDesktopServices>
#include <QFrame>
#include <QHBoxLayout>
#include <QMenu>
#include <QPainter>
#include <QPixmap>
#include <QRegularExpressionValidator>
#include <QScrollBar>
#include <QStyle>
#include <QTimer>
#include <QUrl>
#include <QVBoxLayout>

namespace {

QFrame *makeCard(QWidget *parent = nullptr) {
    auto *frame = new QFrame(parent);
    frame->setObjectName(QStringLiteral("card"));
    frame->setFrameShape(QFrame::StyledPanel);
    return frame;
}

QLabel *makeSectionTitle(const QString &text, QWidget *parent = nullptr) {
    auto *label = new QLabel(text, parent);
    label->setObjectName(QStringLiteral("sectionTitle"));
    return label;
}

}  // namespace

MainWindow::MainWindow(HostController *controller, QWidget *parent)
    : QMainWindow(parent),
      controller_(controller) {
    setWindowTitle(QStringLiteral("RePad Desktop"));
    setMinimumSize(780, 560);
    resize(840, 610);

    setupUi();
    applyDarkTheme();
    setupTray();

    connect(controller_, &HostController::runningChanged, this, &MainWindow::updateRunningUI);
    connect(controller_, &HostController::ch9329StatusChanged, this, &MainWindow::updateCh9329UI);
    connect(controller_, &HostController::presetPinChanged, this, &MainWindow::updatePresetPinUI);
    connect(controller_, &HostController::pairedDevicesChanged, this, &MainWindow::updatePairedDevicesUI);
    connect(controller_, &HostController::logLineReceived, this, &MainWindow::appendLogLine);
    connect(controller_, &HostController::statusBanner, this, &MainWindow::showStatusBanner);

    onRefreshIpsClicked();
    updatePresetPinUI(controller_->presetPinEnabled(), controller_->presetPin());
    updateRunningUI(controller_->isRunning());
    controller_->refreshPairedDevices();

    // Auto-start RePad-Host right after window shows
    QTimer::singleShot(250, controller_, &HostController::startHost);
}

void MainWindow::setupUi() {
    auto *central = new QWidget(this);
    auto *rootLayout = new QVBoxLayout(central);
    rootLayout->setContentsMargins(20, 18, 20, 16);
    rootLayout->setSpacing(14);

    // 1. Header Bar
    auto *headerLayout = new QHBoxLayout();
    headerLayout->setSpacing(12);

    auto *titleCol = new QVBoxLayout();
    titleCol->setSpacing(2);
    auto *titleLbl = new QLabel(QStringLiteral("RePad Desktop"), this);
    titleLbl->setObjectName(QStringLiteral("appTitle"));
    auto *subLbl = new QLabel(QStringLiteral("低延迟串流与硬件 HID 主机控制台"), this);
    subLbl->setObjectName(QStringLiteral("appSubtitle"));
    titleCol->addWidget(titleLbl);
    titleCol->addWidget(subLbl);

    statusPill_ = new QLabel(QStringLiteral("● 未启动"), this);
    statusPill_->setObjectName(QStringLiteral("pillStopped"));

    startStopBtn_ = new QPushButton(QStringLiteral("启动主机"), this);
    startStopBtn_->setObjectName(QStringLiteral("primaryBtn"));
    connect(startStopBtn_, &QPushButton::clicked, this, [this]() {
        if (controller_->isRunning()) {
            controller_->stopHost();
        } else {
            controller_->startHost();
        }
    });

    restartBtn_ = new QPushButton(QStringLiteral("重启"), this);
    connect(restartBtn_, &QPushButton::clicked, controller_, &HostController::restartHost);

    headerLayout->addLayout(titleCol);
    headerLayout->addStretch();
    headerLayout->addWidget(statusPill_);
    headerLayout->addWidget(startStopBtn_);
    headerLayout->addWidget(restartBtn_);
    rootLayout->addLayout(headerLayout);

    // Banner notification (hidden until needed)
    bannerLabel_ = new QLabel(this);
    bannerLabel_->setObjectName(QStringLiteral("bannerInfo"));
    bannerLabel_->setWordWrap(true);
    bannerLabel_->setVisible(false);
    rootLayout->addWidget(bannerLabel_);

    // 2. Main Two-Column Content
    auto *contentLayout = new QHBoxLayout();
    contentLayout->setSpacing(16);

    // Left Column: Host Status + Paired Devices
    auto *leftCol = new QVBoxLayout();
    leftCol->setSpacing(14);

    auto *hostCard = makeCard(this);
    auto *hostCardLayout = new QVBoxLayout(hostCard);
    hostCardLayout->setContentsMargins(16, 14, 16, 14);
    hostCardLayout->setSpacing(10);
    hostCardLayout->addWidget(makeSectionTitle(QStringLiteral("本机网络与硬件输入"), hostCard));

    hostNameLabel_ = new QLabel(QStringLiteral("主机名：%1  ·  端口：47989").arg(controller_->hostName()), hostCard);
    hostNameLabel_->setObjectName(QStringLiteral("mutedText"));
    hostCardLayout->addWidget(hostNameLabel_);

    auto *ipRow = new QHBoxLayout();
    ipRow->setSpacing(8);
    ipCombo_ = new QComboBox(hostCard);
    ipCombo_->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Fixed);
    connect(ipCombo_, QOverload<int>::of(&QComboBox::currentIndexChanged), this, [this](int) {
        refreshQrCode();
    });
    auto *refreshIpBtn = new QPushButton(QStringLiteral("刷新"), hostCard);
    connect(refreshIpBtn, &QPushButton::clicked, this, &MainWindow::onRefreshIpsClicked);
    auto *copyBtn = new QPushButton(QStringLiteral("复制"), hostCard);
    connect(copyBtn, &QPushButton::clicked, this, &MainWindow::onCopyInfoClicked);
    ipRow->addWidget(ipCombo_);
    ipRow->addWidget(refreshIpBtn);
    ipRow->addWidget(copyBtn);
    hostCardLayout->addLayout(ipRow);

    ch9329Badge_ = new QLabel(QStringLiteral("正在检测 CH9329F 硬件 HID..."), hostCard);
    ch9329Badge_->setObjectName(QStringLiteral("hwBadgeWarn"));
    ch9329Badge_->setWordWrap(true);
    hostCardLayout->addWidget(ch9329Badge_);

    leftCol->addWidget(hostCard);

    // Paired Devices Card
    auto *pairedCard = makeCard(this);
    auto *pairedLayout = new QVBoxLayout(pairedCard);
    pairedLayout->setContentsMargins(16, 14, 16, 14);
    pairedLayout->setSpacing(10);

    auto *pairedHeader = new QHBoxLayout();
    pairedHeader->addWidget(makeSectionTitle(QStringLiteral("已信任的移动设备"), pairedCard));
    pairedHeader->addStretch();
    auto *refreshPairedBtn = new QPushButton(QStringLiteral("刷新"), pairedCard);
    connect(refreshPairedBtn, &QPushButton::clicked, controller_, &HostController::refreshPairedDevices);
    auto *webUiBtn = new QPushButton(QStringLiteral("高级设置"), pairedCard);
    connect(webUiBtn, &QPushButton::clicked, this, &MainWindow::onOpenWebUiClicked);
    pairedHeader->addWidget(refreshPairedBtn);
    pairedHeader->addWidget(webUiBtn);
    pairedLayout->addLayout(pairedHeader);

    pairedList_ = new QListWidget(pairedCard);
    pairedList_->setMinimumHeight(140);
    pairedLayout->addWidget(pairedList_);

    leftCol->addWidget(pairedCard, 1);

    // Right Column: Preset PIN + QR Code
    auto *pinCard = makeCard(this);
    pinCard->setFixedWidth(340);
    auto *pinLayout = new QVBoxLayout(pinCard);
    pinLayout->setContentsMargins(18, 16, 18, 16);
    pinLayout->setSpacing(12);

    pinLayout->addWidget(makeSectionTitle(QStringLiteral("快速配对（预设 PIN + 扫码）"), pinCard));

    presetPinCheck_ = new QCheckBox(QStringLiteral("允许手机使用预设 4 位 PIN 自动配对"), pinCard);
    connect(presetPinCheck_, &QCheckBox::toggled, this, &MainWindow::onPresetToggleChanged);
    pinLayout->addWidget(presetPinCheck_);

    auto *pinRow = new QHBoxLayout();
    pinRow->setSpacing(8);
    pinInput_ = new QLineEdit(pinCard);
    pinInput_->setObjectName(QStringLiteral("pinInput"));
    pinInput_->setMaxLength(4);
    pinInput_->setAlignment(Qt::AlignCenter);
    pinInput_->setValidator(new QRegularExpressionValidator(QRegularExpression(QStringLiteral("^[0-9]{0,4}$")), pinInput_));
    pinInput_->setPlaceholderText(QStringLiteral("0000"));
    connect(pinInput_, &QLineEdit::returnPressed, this, &MainWindow::onSavePinClicked);

    savePinBtn_ = new QPushButton(QStringLiteral("保存"), pinCard);
    savePinBtn_->setObjectName(QStringLiteral("primaryBtn"));
    connect(savePinBtn_, &QPushButton::clicked, this, &MainWindow::onSavePinClicked);

    randomPinBtn_ = new QPushButton(QStringLiteral("换码"), pinCard);
    connect(randomPinBtn_, &QPushButton::clicked, this, &MainWindow::onRandomPinClicked);

    pinRow->addWidget(pinInput_, 1);
    pinRow->addWidget(savePinBtn_);
    pinRow->addWidget(randomPinBtn_);
    pinLayout->addLayout(pinRow);

    // QR Code Preview Box
    auto *qrWrap = new QFrame(pinCard);
    qrWrap->setObjectName(QStringLiteral("qrWrap"));
    auto *qrWrapLayout = new QVBoxLayout(qrWrap);
    qrWrapLayout->setContentsMargins(10, 10, 10, 10);
    qrWrapLayout->setAlignment(Qt::AlignCenter);

    qrImageLabel_ = new QLabel(qrWrap);
    qrImageLabel_->setAlignment(Qt::AlignCenter);
    qrImageLabel_->setFixedSize(220, 220);
    qrWrapLayout->addWidget(qrImageLabel_);
    pinLayout->addWidget(qrWrap, 0, Qt::AlignHCenter);

    qrHintLabel_ = new QLabel(
        QStringLiteral("用 iPhone 打开 RePad App 点击「扫码快速连接」，\n"
                       "或输入本机 IP 与上方 4 位 PIN 即可免浏览器秒连。\n"
                       "安全保护：连续输错 5 次自动锁定 60 秒。"),
        pinCard
    );
    qrHintLabel_->setObjectName(QStringLiteral("mutedText"));
    qrHintLabel_->setWordWrap(true);
    qrHintLabel_->setAlignment(Qt::AlignCenter);
    pinLayout->addWidget(qrHintLabel_);
    pinLayout->addStretch();

    contentLayout->addLayout(leftCol, 1);
    contentLayout->addWidget(pinCard, 0);
    rootLayout->addLayout(contentLayout, 1);

    // 3. Collapsible Live Logs
    auto *logHeader = new QHBoxLayout();
    toggleLogsBtn_ = new QPushButton(QStringLiteral("展开实时主机日志 ▾"), this);
    toggleLogsBtn_->setObjectName(QStringLiteral("linkBtn"));
    connect(toggleLogsBtn_, &QPushButton::clicked, this, &MainWindow::onToggleLogsClicked);
    logHeader->addWidget(toggleLogsBtn_);
    logHeader->addStretch();
    rootLayout->addLayout(logHeader);

    logView_ = new QPlainTextEdit(this);
    logView_->setReadOnly(true);
    logView_->setMaximumBlockCount(400);
    logView_->setFixedHeight(140);
    logView_->setVisible(false);
    rootLayout->addWidget(logView_);

    setCentralWidget(central);
}

void MainWindow::applyDarkTheme() {
    setStyleSheet(QStringLiteral(R"(
        QMainWindow, QWidget {
            background-color: #0D1117;
            color: #E6EDF3;
            font-family: -apple-system, "PingFang SC", "Segoe UI", sans-serif;
            font-size: 13px;
        }
        #appTitle {
            font-size: 20px;
            font-weight: 700;
            color: #FFFFFF;
        }
        #appSubtitle, #mutedText {
            color: #8B949E;
            font-size: 12px;
        }
        #sectionTitle {
            font-size: 14px;
            font-weight: 600;
            color: #F0F6FC;
        }
        #card {
            background-color: #161B22;
            border: 1px solid #30363D;
            border-radius: 12px;
        }
        #qrWrap {
            background-color: #FFFFFF;
            border-radius: 12px;
        }
        #pinInput {
            background-color: #0D1117;
            border: 1px solid #30363D;
            border-radius: 8px;
            padding: 6px 10px;
            font-family: "SF Mono", Menlo, Consolas, monospace;
            font-size: 24px;
            font-weight: 700;
            letter-spacing: 6px;
            color: #58A6FF;
        }
        #pinInput:focus {
            border-color: #58A6FF;
        }
        #pillRunning {
            background-color: #132F1E;
            color: #3FB950;
            border: 1px solid #238636;
            border-radius: 12px;
            padding: 4px 12px;
            font-weight: 600;
        }
        #pillStopped {
            background-color: #2A1619;
            color: #F85149;
            border: 1px solid #DA3633;
            border-radius: 12px;
            padding: 4px 12px;
            font-weight: 600;
        }
        #hwBadgeOk {
            background-color: #132F1E;
            color: #3FB950;
            border: 1px solid #238636;
            border-radius: 8px;
            padding: 8px 10px;
            font-size: 12px;
        }
        #hwBadgeWarn {
            background-color: #2B2111;
            color: #D29922;
            border: 1px solid #9E6A03;
            border-radius: 8px;
            padding: 8px 10px;
            font-size: 12px;
        }
        #bannerInfo {
            background-color: #12263F;
            color: #79C0FF;
            border: 1px solid #1F6FEB;
            border-radius: 8px;
            padding: 8px 12px;
        }
        #bannerError {
            background-color: #331618;
            color: #FFA198;
            border: 1px solid #DA3633;
            border-radius: 8px;
            padding: 8px 12px;
        }
        QPushButton {
            background-color: #21262D;
            color: #E6EDF3;
            border: 1px solid #363B42;
            border-radius: 8px;
            padding: 6px 12px;
            font-weight: 500;
        }
        QPushButton:hover {
            background-color: #30363D;
        }
        QPushButton:pressed {
            background-color: #161B22;
        }
        #primaryBtn {
            background-color: #238636;
            border-color: #2EA043;
            color: #FFFFFF;
            font-weight: 600;
        }
        #primaryBtn:hover {
            background-color: #2EA043;
        }
        #dangerBtn {
            background-color: #B62324;
            border-color: #DA3633;
            color: #FFFFFF;
            font-weight: 600;
        }
        #dangerBtn:hover {
            background-color: #DA3633;
        }
        #linkBtn {
            background: transparent;
            border: none;
            color: #8B949E;
            padding: 2px 4px;
        }
        #linkBtn:hover {
            color: #E6EDF3;
        }
        QComboBox, QListWidget, QPlainTextEdit {
            background-color: #0D1117;
            border: 1px solid #30363D;
            border-radius: 8px;
            padding: 5px 8px;
            color: #E6EDF3;
        }
        QListWidget::item {
            padding: 6px 8px;
            border-bottom: 1px solid #21262D;
        }
        QPlainTextEdit {
            font-family: "SF Mono", Menlo, Consolas, monospace;
            font-size: 11px;
        }
        QCheckBox {
            spacing: 8px;
            color: #E6EDF3;
        }
    )"));
}

QIcon MainWindow::createAppIcon(bool running) const {
    // Direction B minimalist bold gamepad glyph for sharp 16-32px menu bar / system tray clarity
    QPixmap pm(64, 64);
    pm.fill(Qt::transparent);
    QPainter p(&pm);
    p.setRenderHint(QPainter::Antialiasing, true);

    const QColor fg = running ? QColor(QStringLiteral("#4AF2A1")) : QColor(QStringLiteral("#8B949E"));
    const QColor bg(QStringLiteral("#080E1A"));

    // Rounded square dark plate
    p.setPen(Qt::NoPen);
    p.setBrush(bg);
    p.drawRoundedRect(2, 2, 60, 60, 14, 14);

    // Subtle chamfered back screen card
    p.setBrush(running ? QColor(QStringLiteral("#1E4E68")) : QColor(QStringLiteral("#2D333B")));
    p.drawRoundedRect(18, 13, 36, 24, 6, 6);

    // Bold pill gamepad outline
    p.setBrush(bg);
    p.setPen(QPen(fg, 4.5, Qt::SolidLine, Qt::RoundCap, Qt::RoundJoin));
    p.drawRoundedRect(10, 20, 42, 26, 13, 13);

    // Chunky D-pad "+" on left
    p.setPen(Qt::NoPen);
    p.setBrush(fg);
    p.drawRoundedRect(QRectF(17.0, 30.5, 11.0, 5.0), 2.0, 2.0);
    p.drawRoundedRect(QRectF(20.0, 27.5, 5.0, 11.0), 2.0, 2.0);

    // 2 bold diagonal action dots on right
    p.drawEllipse(QPointF(38, 36), 3.3, 3.3);
    p.drawEllipse(QPointF(44, 30), 3.3, 3.3);

    return QIcon(pm);
}

void MainWindow::setupTray() {
    if (!QSystemTrayIcon::isSystemTrayAvailable()) {
        return;
    }
    trayIcon_ = new QSystemTrayIcon(createAppIcon(false), this);
    auto *menu = new QMenu(this);

    auto *showAct = menu->addAction(QStringLiteral("打开 RePad Desktop"));
    connect(showAct, &QAction::triggered, this, [this]() {
        showNormal();
        raise();
        activateWindow();
    });

    trayStartStopAction_ = menu->addAction(QStringLiteral("启动主机"));
    connect(trayStartStopAction_, &QAction::triggered, this, [this]() {
        if (controller_->isRunning()) {
            controller_->stopHost();
        } else {
            controller_->startHost();
        }
    });

    auto *copyAct = menu->addAction(QStringLiteral("复制本机 IP 与 PIN"));
    connect(copyAct, &QAction::triggered, this, &MainWindow::onCopyInfoClicked);

    menu->addSeparator();
    auto *quitAct = menu->addAction(QStringLiteral("完全退出 RePad"));
    connect(quitAct, &QAction::triggered, this, &MainWindow::onQuitApp);

    trayIcon_->setContextMenu(menu);
    trayIcon_->setToolTip(QStringLiteral("RePad Desktop"));
    connect(trayIcon_, &QSystemTrayIcon::activated, this, [this](QSystemTrayIcon::ActivationReason reason) {
        if (reason == QSystemTrayIcon::Trigger || reason == QSystemTrayIcon::DoubleClick) {
            showNormal();
            raise();
            activateWindow();
        }
    });
    trayIcon_->show();
}

void MainWindow::closeEvent(QCloseEvent *event) {
    if (!forceQuit_ && trayIcon_ && trayIcon_->isVisible()) {
        hide();
        event->ignore();
        return;
    }
    controller_->stopHost();
    event->accept();
}

void MainWindow::onQuitApp() {
    forceQuit_ = true;
    controller_->stopHost();
    qApp->quit();
}

void MainWindow::updateRunningUI(bool running) {
    statusPill_->setText(running ? QStringLiteral("● 主机运行中") : QStringLiteral("● 已停止"));
    statusPill_->setObjectName(running ? QStringLiteral("pillRunning") : QStringLiteral("pillStopped"));
    statusPill_->style()->unpolish(statusPill_);
    statusPill_->style()->polish(statusPill_);

    startStopBtn_->setText(running ? QStringLiteral("停止主机") : QStringLiteral("启动主机"));
    startStopBtn_->setObjectName(running ? QStringLiteral("dangerBtn") : QStringLiteral("primaryBtn"));
    startStopBtn_->style()->unpolish(startStopBtn_);
    startStopBtn_->style()->polish(startStopBtn_);

    restartBtn_->setEnabled(running);
    if (trayIcon_) {
        trayIcon_->setIcon(createAppIcon(running));
    }
    if (trayStartStopAction_) {
        trayStartStopAction_->setText(running ? QStringLiteral("停止主机") : QStringLiteral("启动主机"));
    }
}

void MainWindow::updateCh9329UI(bool active, const QString &statusText) {
    ch9329Badge_->setText(statusText);
    ch9329Badge_->setObjectName(active ? QStringLiteral("hwBadgeOk") : QStringLiteral("hwBadgeWarn"));
    ch9329Badge_->style()->unpolish(ch9329Badge_);
    ch9329Badge_->style()->polish(ch9329Badge_);
}

void MainWindow::updatePresetPinUI(bool enabled, const QString &pin) {
    presetPinCheck_->blockSignals(true);
    presetPinCheck_->setChecked(enabled);
    presetPinCheck_->blockSignals(false);

    pinInput_->setText(pin);
    pinInput_->setEnabled(enabled);
    savePinBtn_->setEnabled(enabled);
    randomPinBtn_->setEnabled(enabled);
    refreshQrCode();
}

void MainWindow::updatePairedDevicesUI(const QVector<PairedDeviceInfo> &devices) {
    pairedList_->clear();
    if (devices.isEmpty()) {
        pairedList_->addItem(QStringLiteral("暂无已配对设备 · 请用手机扫码或输 PIN 连接"));
        return;
    }
    for (const auto &dev : devices) {
        const QString status = dev.enabled ? QStringLiteral("已授权") : QStringLiteral("已禁用");
        pairedList_->addItem(QStringLiteral("📱 %1  (%2)").arg(dev.name, status));
    }
}

void MainWindow::appendLogLine(const QString &line, bool highlight) {
    Q_UNUSED(highlight);
    logView_->appendPlainText(line);
    if (auto *sb = logView_->verticalScrollBar()) {
        sb->setValue(sb->maximum());
    }
}

void MainWindow::showStatusBanner(const QString &message, bool isError) {
    bannerLabel_->setText(message);
    bannerLabel_->setObjectName(isError ? QStringLiteral("bannerError") : QStringLiteral("bannerInfo"));
    bannerLabel_->style()->unpolish(bannerLabel_);
    bannerLabel_->style()->polish(bannerLabel_);
    bannerLabel_->setVisible(true);
}

void MainWindow::onSavePinClicked() {
    controller_->setPresetPin(presetPinCheck_->isChecked(), pinInput_->text().trimmed());
    showStatusBanner(QStringLiteral("预设 PIN 已保存并实时生效"), false);
}

void MainWindow::onRandomPinClicked() {
    const QString next = controller_->regenerateRandomPin();
    showStatusBanner(QStringLiteral("已切换新 PIN：%1（二维码已同步更新）").arg(next), false);
}

void MainWindow::onPresetToggleChanged(bool checked) {
    controller_->setPresetPin(checked, pinInput_->text().trimmed());
}

void MainWindow::onCopyInfoClicked() {
    const QString ip = currentSelectedIp();
    const QString text = controller_->presetPinEnabled()
        ? QStringLiteral("IP: %1 | PIN: %2").arg(ip, controller_->presetPin())
        : QStringLiteral("IP: %1").arg(ip);
    QApplication::clipboard()->setText(text);
    showStatusBanner(QStringLiteral("已复制到剪贴板：%1").arg(text), false);
}

void MainWindow::onRefreshIpsClicked() {
    const QString prevIp = currentSelectedIp();
    ipCombo_->blockSignals(true);
    ipCombo_->clear();
    const auto ips = controller_->lanAddresses();
    int restoreIdx = 0;
    for (int i = 0; i < ips.size(); ++i) {
        ipCombo_->addItem(ips[i].label, ips[i].ip);
        if (ips[i].ip == prevIp) {
            restoreIdx = i;
        }
    }
    ipCombo_->setCurrentIndex(restoreIdx);
    ipCombo_->blockSignals(false);
    refreshQrCode();
}

void MainWindow::onOpenWebUiClicked() {
    QDesktopServices::openUrl(QUrl(QStringLiteral("https://localhost:47990")));
}

void MainWindow::onToggleLogsClicked() {
    const bool show = !logView_->isVisible();
    logView_->setVisible(show);
    toggleLogsBtn_->setText(show ? QStringLiteral("收起实时主机日志 ▴") : QStringLiteral("展开实时主机日志 ▾"));
}

QString MainWindow::currentSelectedIp() const {
    return ipCombo_->currentData().toString();
}

void MainWindow::refreshQrCode() {
    const QString ip = currentSelectedIp();
    if (ip.isEmpty()) {
        return;
    }
    const QString uri = controller_->buildPairingUri(ip);
    const QrCode qr = QrCode::encodeText(uri);
    if (!qr.isValid()) {
        qrImageLabel_->setText(QStringLiteral("二维码生成失败"));
        return;
    }
    const QImage img = qr.toImage(220, 3);
    qrImageLabel_->setPixmap(QPixmap::fromImage(img).scaled(
        qrImageLabel_->size(),
        Qt::KeepAspectRatio,
        Qt::FastTransformation
    ));
}

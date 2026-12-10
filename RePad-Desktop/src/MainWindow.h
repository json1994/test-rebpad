#pragma once

#include "HostController.h"

#include <QCheckBox>
#include <QCloseEvent>
#include <QComboBox>
#include <QLabel>
#include <QLineEdit>
#include <QListWidget>
#include <QMainWindow>
#include <QPlainTextEdit>
#include <QPushButton>
#include <QSystemTrayIcon>

class MainWindow : public QMainWindow {
    Q_OBJECT

public:
    explicit MainWindow(HostController *controller, QWidget *parent = nullptr);

protected:
    void closeEvent(QCloseEvent *event) override;

private slots:
    void updateRunningUI(bool running);
    void updateCh9329UI(bool active, const QString &statusText);
    void updatePresetPinUI(bool enabled, const QString &pin);
    void updatePairedDevicesUI(const QVector<PairedDeviceInfo> &devices);
    void appendLogLine(const QString &line, bool highlight);
    void showStatusBanner(const QString &message, bool isError);

    void onSavePinClicked();
    void onRandomPinClicked();
    void onPresetToggleChanged(bool checked);
    void onCopyInfoClicked();
    void onRefreshIpsClicked();
    void onOpenWebUiClicked();
    void onToggleLogsClicked();
    void onQuitApp();

private:
    void setupUi();
    void setupTray();
    void applyDarkTheme();
    void refreshQrCode();
    QString currentSelectedIp() const;
    QIcon createAppIcon(bool running) const;

    HostController *controller_ = nullptr;
    QSystemTrayIcon *trayIcon_ = nullptr;
    QAction *trayStartStopAction_ = nullptr;
    bool forceQuit_ = false;

    // Header
    QLabel *statusPill_ = nullptr;
    QPushButton *startStopBtn_ = nullptr;
    QPushButton *restartBtn_ = nullptr;
    QLabel *bannerLabel_ = nullptr;

    // Left panel: Host & Hardware + Paired Devices
    QLabel *hostNameLabel_ = nullptr;
    QComboBox *ipCombo_ = nullptr;
    QLabel *ch9329Badge_ = nullptr;
    QListWidget *pairedList_ = nullptr;

    // Right panel: Preset PIN + QR Code
    QCheckBox *presetPinCheck_ = nullptr;
    QLineEdit *pinInput_ = nullptr;
    QPushButton *savePinBtn_ = nullptr;
    QPushButton *randomPinBtn_ = nullptr;
    QLabel *qrImageLabel_ = nullptr;
    QLabel *qrHintLabel_ = nullptr;

    // Logs drawer
    QPushButton *toggleLogsBtn_ = nullptr;
    QPlainTextEdit *logView_ = nullptr;
};

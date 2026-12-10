#include "HostController.h"
#include "MainWindow.h"

#include <QApplication>

int main(int argc, char *argv[]) {
    QApplication app(argc, argv);
    app.setApplicationName(QStringLiteral("RePad Desktop"));
    app.setOrganizationName(QStringLiteral("RePad"));
    app.setQuitOnLastWindowClosed(false);

    HostController controller;
    MainWindow window(&controller);
    window.show();

    return app.exec();
}

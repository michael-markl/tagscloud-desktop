/*
 * SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

// Checks an installed dolphin-tagscloud package the way Dolphin uses it: finds the overlay and the
// action plugin in Qt's plugin directories, loads them, and talks to them through a stand-in for
// the client's socket. Exits with 0 when both plugins work, else prints why and exits with 1.

#include "config.h"

#include <KAbstractFileItemActionPlugin>
#include <KFileItem>
#include <KFileItemListProperties>
#include <KOverlayIconPlugin>
#include <KPluginFactory>

#include <QApplication>
#include <QDeadlineTimer>
#include <QDir>
#include <QFileInfo>
#include <QLocalServer>
#include <QLocalSocket>
#include <QMenu>
#include <QPluginLoader>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QUrl>
#include <QWidget>

#include <cstdio>

namespace
{

constexpr auto timeoutMilliseconds = 10000;
constexpr auto pollMilliseconds = 50;
constexpr auto shareMenuItemText = "Share options";

#if QT_VERSION >= QT_VERSION_CHECK(6, 0, 0)
constexpr auto pluginNamespace = "kf6";
#else
constexpr auto pluginNamespace = "kf5";
#endif

int fail(const QString &message)
{
    std::fprintf(stderr, "FAIL: %s\n", qPrintable(message));
    return 1;
}

// Returns the plugin file in the first of Qt's plugin directories that holds it, as Dolphin finds it.
QString findPlugin(const QString &kind)
{
    const auto fileName = QStringLiteral("%1/%2/%3dolphin%4plugin.so")
                              .arg(QLatin1String(pluginNamespace),
                                   kind == QLatin1String("overlay") ? QStringLiteral("overlayicon") : QStringLiteral("kfileitemaction"),
                                   QLatin1String(APPLICATION_EXECUTABLE),
                                   kind);
    const auto libraryPaths = QCoreApplication::libraryPaths();
    for (const auto &directory : libraryPaths) {
        const auto path = directory + QLatin1Char('/') + fileName;
        if (QFileInfo::exists(path)) {
            return path;
        }
    }
    std::fprintf(stderr, "%s is in none of: %s\n", qPrintable(fileName), qPrintable(libraryPaths.join(QStringLiteral(", "))));
    return {};
}

// Answers the plugins like the client's socket API does, for one sync folder.
void serveClientSocket(QLocalServer *server, const QString &syncFolder)
{
    QObject::connect(server, &QLocalServer::newConnection, server, [server, syncFolder] {
        auto socket = server->nextPendingConnection();
        socket->write("REGISTER_PATH:" + syncFolder.toUtf8() + "\n");
        QObject::connect(socket, &QLocalSocket::readyRead, socket, [socket] {
            while (socket->canReadLine()) {
                const auto line = socket->readLine().trimmed();
                if (line == "VERSION:") {
                    socket->write("VERSION:1.0:1.1\n");
                } else if (line == "GET_STRINGS:") {
                    socket->write("STRING:CONTEXT_MENU_TITLE:" APPLICATION_NAME "\nGET_STRINGS:END\n");
                } else if (line.startsWith("RETRIEVE_FILE_STATUS:")) {
                    socket->write("STATUS:OK:" + line.mid(line.indexOf(':') + 1) + "\n");
                } else if (line.startsWith("GET_MENU_ITEMS:")) {
                    socket->write(QByteArray("GET_MENU_ITEMS:BEGIN\nMENU_ITEM:SHARE::") + shareMenuItemText + "\nGET_MENU_ITEMS:END\n");
                }
            }
        });
    });
}

template<typename Check>
bool waitFor(Check check)
{
    QDeadlineTimer deadline(timeoutMilliseconds);
    while (!deadline.hasExpired()) {
        if (check()) {
            return true;
        }
        QCoreApplication::processEvents(QEventLoop::AllEvents, pollMilliseconds);
    }
    return check();
}

}

int main(int argc, char **argv)
{
    QApplication app(argc, argv);

    QTemporaryDir syncFolder;
    if (!syncFolder.isValid()) {
        return fail(QStringLiteral("cannot create a sync folder"));
    }
    const auto syncFolderPath = QDir(syncFolder.path()).canonicalPath();

    const auto socketDirectory = QStandardPaths::writableLocation(QStandardPaths::RuntimeLocation) + QStringLiteral("/" APPLICATION_SHORTNAME);
    QDir().mkpath(socketDirectory);
    const auto socketPath = socketDirectory + QStringLiteral("/socket");
    QLocalServer::removeServer(socketPath);
    QLocalServer server;
    if (!server.listen(socketPath)) {
        return fail(QStringLiteral("cannot listen on %1: %2").arg(socketPath, server.errorString()));
    }
    serveClientSocket(&server, syncFolderPath);

    const auto overlayPath = findPlugin(QStringLiteral("overlay"));
    if (overlayPath.isEmpty()) {
        return fail(QStringLiteral("the overlay plugin is not installed where Qt looks for plugins"));
    }
    QPluginLoader overlayLoader(overlayPath);
    const auto overlayPlugin = qobject_cast<KOverlayIconPlugin *>(overlayLoader.instance());
    if (!overlayPlugin) {
        return fail(QStringLiteral("cannot load %1: %2").arg(overlayPath, overlayLoader.errorString()));
    }
    const auto folderUrl = QUrl::fromLocalFile(syncFolderPath);
    if (!waitFor([&] {
            return overlayPlugin->getOverlays(folderUrl).contains(QStringLiteral("vcs-normal"));
        })) {
        return fail(QStringLiteral("the overlay plugin shows no synced state for %1").arg(syncFolderPath));
    }
    std::printf("overlay plugin %s shows the state from the client's socket\n", qPrintable(overlayPath));

    const auto actionPath = findPlugin(QStringLiteral("action"));
    if (actionPath.isEmpty()) {
        return fail(QStringLiteral("the action plugin is not installed where Qt looks for plugins"));
    }
    QPluginLoader actionLoader(actionPath);
    const auto factory = qobject_cast<KPluginFactory *>(actionLoader.instance());
    if (!factory) {
        return fail(QStringLiteral("cannot load %1: %2").arg(actionPath, actionLoader.errorString()));
    }
    const auto actionPlugin = factory->create<KAbstractFileItemActionPlugin>(nullptr, QVariantList());
    if (!actionPlugin) {
        return fail(QStringLiteral("%1 creates no file item action plugin").arg(actionPath));
    }
    QWidget parentWidget;
    const KFileItemListProperties items(KFileItemList{KFileItem(folderUrl)});
    QString menuText;
    const auto menuShown = waitFor([&] {
        const auto actions = actionPlugin->actions(items, &parentWidget);
        if (actions.isEmpty() || !actions.first()->menu()) {
            return false;
        }
        const auto menuActions = actions.first()->menu()->actions();
        for (const auto action : menuActions) {
            menuText += action->text();
        }
        return menuText.contains(QLatin1String(shareMenuItemText));
    });
    if (!menuShown) {
        return fail(QStringLiteral("the action plugin shows no menu item from the client's socket"));
    }
    std::printf("action plugin %s shows the menu from the client's socket\n", qPrintable(actionPath));
    return 0;
}

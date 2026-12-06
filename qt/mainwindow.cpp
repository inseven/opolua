/*
 * Copyright (C) 2021-2026 Jason Morley, Tom Sutcliffe
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along
 * with this program; if not, write to the Free Software Foundation, Inc.,
 * 51 Franklin Street, Fifth Floor, Boston, MA 02110-1301 USA.
 */

#include "mainwindow.h"

#include <QDesktopServices>
#include <QFileDialog>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMessageBox>
#include <QMimeData>
#include <QSettings>
#include <QStandardPaths>
#include <QUrlQuery>

#ifdef Q_OS_MACOS
#include <sys/xattr.h>
#include <CoreFoundation/CoreFoundation.h>
#endif

#include "ui_mainwindow.h"
#include "importwizard.h"
#include "oplapplication.h"
#include "oplruntimegui.h"
#include "debuggerwindow.h"
#include "softwareindexwizard.h"

MainWindow::MainWindow(QWidget *parent)
    : QMainWindow(parent)
    , ui(new Ui::MainWindow)
    , mCloseSent(false)
    , mForceClosing(false)
{
    ui->setupUi(this);
    setAttribute(Qt::WA_DeleteOnClose);
    setAcceptDrops(true);
#ifdef Q_OS_MACOS
    // This should be ctrl-esc on ALL platforms
    ui->actionStop->setShortcut(QCoreApplication::translate("MainWindow", "Meta+Esc", nullptr));
    // And these don't need to be ctrl-alt (-> cmd-alt on mac)
    ui->actionNewWindow->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+N", nullptr));
    ui->actionOpen->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+O", nullptr));
    ui->actionWelcome->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+L", nullptr));
    ui->actionInstall->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+I", nullptr));
    ui->actionImportApp->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+Shift+I", nullptr));
    ui->actionDebugLog->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+D", nullptr));
    ui->actionOpenSharedFolder->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+F", nullptr));
    ui->actionClose->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+W", nullptr));
    ui->actionForceClose->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+Shift+W", nullptr));
    ui->actionRestart->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+R", nullptr));
    ui->actionReportIssue->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+P", nullptr));
    ui->actionOpenSoftwareIndexUrl->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+Shift+B", nullptr));
    ui->actionSoftwareIndex->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+B", nullptr));

    ui->actionFaster->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+=", nullptr));
    ui->actionSlower->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+-", nullptr));
    ui->actionFullSpeed->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+9", nullptr));
    ui->actionDefaultSpeed->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+0", nullptr));

    ui->actionScale1x->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+1", nullptr));
    ui->actionScale2x->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+2", nullptr));
    ui->actionScale3x->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+3", nullptr));
    ui->actionScale4x->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+4", nullptr));

    ui->actionOsaris->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+S", nullptr));
    ui->actionSeries5->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+5", nullptr));
    ui->actionSeries7->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+7", nullptr));
    ui->actionGeofoxOne->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+G", nullptr));
    ui->actionRevo->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+E", nullptr));
    ui->actionSeries3->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+T", nullptr));
    ui->actionSiena->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+Y", nullptr));
    ui->actionSeries3c->setShortcut(QCoreApplication::translate("MainWindow", "Ctrl+U", nullptr));
#endif

    mStatusLabel = new QLabel(this);
    ui->statusbar->addWidget(mStatusLabel);

    mSpeedLabel = new QLabel(this);
    ui->statusbar->addPermanentWidget(mSpeedLabel);

    auto runtime = ui->screen->getRuntime();
    runtime->setSpeed(OplRuntime::DefaultSpeed);

    connect(ui->actionAbout, &QAction::triggered, gApp, &OplApplication::showAboutWindow);
    // Don't just use QWidget::close() because there might be about windows etc without menubars
    connect(ui->actionClose, &QAction::triggered, gApp, &OplApplication::closeActiveWindow);
    connect(ui->actionForceClose, &QAction::triggered, this, &MainWindow::forceClose);
    connect(ui->actionSendCloseEvent, &QAction::triggered, runtime, &OplRuntime::closeEvent);
    connect(ui->actionNewWindow, &QAction::triggered, this, &MainWindow::newWindow);
    connect(ui->actionOpen, &QAction::triggered, this, &MainWindow::openDialog);
    connect(ui->actionWelcome, &QAction::triggered, this, &MainWindow::openWelcome);
    connect(ui->actionInstall, &QAction::triggered, this, &MainWindow::installSis);
    connect(ui->actionImportApp, &QAction::triggered, this, &MainWindow::importApp);
    connect(ui->actionDebugLog, &QAction::triggered, gApp, &OplApplication::showLogWindow);
    connect(ui->actionOpenSharedFolder, &QAction::triggered, this, &MainWindow::openSharedFolder);
    connect(ui->actionStop, &QAction::triggered, runtime, &OplRuntime::interrupt);
    connect(ui->actionRestart, &QAction::triggered, runtime, &OplRuntime::restart);
    connect(ui->actionMenu, &QAction::triggered, runtime, &OplRuntime::pressMenuKey);
    connect(ui->actionDiamond, &QAction::triggered, runtime, &OplRuntime::pressDiamondKey);
    connect(ui->actionHelpKey, &QAction::triggered, runtime, &OplRuntime::pressHelpKey);
    connect(ui->actionSeries3, &QAction::triggered, this, [this] { setDevice(psionSeries3); });
    connect(ui->actionSeries3c, &QAction::triggered, this, [this] { setDevice(psionSeries3c); });
    connect(ui->actionSiena, &QAction::triggered, this, [this] { setDevice(psionSiena); });
    connect(ui->actionOsaris, &QAction::triggered, this, [this] { setDevice(oregonOsaris); });
    connect(ui->actionSeries5, &QAction::triggered, this, [this] { setDevice(psionSeries5); });
    connect(ui->actionSeries7, &QAction::triggered, this, [this] { setDevice(psionSeries7); });
    connect(ui->actionGeofoxOne, &QAction::triggered, this, [this] { setDevice(geofoxOne); });
    connect(ui->actionRevo, &QAction::triggered, this, [this] { setDevice(psionRevo); });
    connect(ui->actionFaster, &QAction::triggered, runtime, &OplRuntime::runFaster);
    connect(ui->actionSlower, &QAction::triggered, runtime, &OplRuntime::runSlower);
    connect(ui->actionDefaultSpeed, &QAction::triggered, this, [this] { getRuntime().setSpeed(OplRuntime::DefaultSpeed); });
    connect(ui->actionFullSpeed, &QAction::triggered, this, [this] { getRuntime().setSpeed(OplRuntime::Fastest); });
    connect(ui->actionScale1x, &QAction::triggered, this, [this] { setScale(1); });
    connect(ui->actionScale2x, &QAction::triggered, this, [this] { setScale(2); });
    connect(ui->actionScale3x, &QAction::triggered, this, [this] { setScale(3); });
    connect(ui->actionScale4x, &QAction::triggered, this, [this] { setScale(4); });
    connect(ui->actionReportIssue, &QAction::triggered, this, &MainWindow::reportIssue);
    connect(ui->actionOpenSoftwareIndexUrl, &QAction::triggered, this, &MainWindow::openSoftwareIndexUrl);
    connect(ui->actionSoftwareIndex, &QAction::triggered, this, &MainWindow::openSoftwareIndexWizard);
    connect(ui->actionOpenDebugger, &QAction::triggered, this, &MainWindow::showDebugger);
    connect(runtime, &OplRuntime::debugLog, gApp, &OplApplication::appendLogging);
    connect(runtime, &OplRuntimeGui::startedRunningApp, this, &MainWindow::startedRunning);
    connect(runtime, &OplRuntime::pauseStateChanged, this, &MainWindow::pauseStateChanged);
    connect(runtime, &OplRuntime::titleChanged, this, &MainWindow::setTitle);
    connect(runtime, &OplRuntime::runComplete, this, &MainWindow::runComplete);
    connect(runtime, &OplRuntime::installationComplete, this, &MainWindow::installationComplete);
    connect(ui->screen, &OplScreenWidget::deviceTypeChanged, this, &MainWindow::onDeviceTypeChanged);
    // connect(runtime, &OplRuntime::escapeStateChanged, ui->actionRestart, &QAction::setEnabled);
    // connect(runtime, &OplRuntime::escapeStateChanged, ui->actionSeries5, &QAction::setEnabled);
    // connect(runtime, &OplRuntime::escapeStateChanged, ui->actionSeries7, &QAction::setEnabled);
    // connect(runtime, &OplRuntime::escapeStateChanged, ui->actionGeofoxOne, &QAction::setEnabled);
    connect(runtime, &OplRuntime::speedChanged, this, &MainWindow::onSpeedChanged);
    connect(gApp, &OplApplication::recentFilesChanged, this, &MainWindow::updateRecents);
    onDeviceTypeChanged();
    updateRecents(gApp->getRecentFiles());
    onSpeedChanged();
    gApp->updateWindowMenu(this, ui->menuWindow);
}

MainWindow::~MainWindow()
{
    delete ui;
}

OplRuntimeGui& MainWindow::getRuntime()
{
    return *ui->screen->getRuntime();
}

void MainWindow::closeEvent(QCloseEvent *event)
{
    if (mForceClosing || !getRuntime().running()) {
        event->accept();
    } else if (mCloseSent) {
        auto ret = QMessageBox::question(this,
            tr("App not responding"),
            tr("The app has not responded to the close event. Forcibly close the app?"));
        if (ret == QMessageBox::Yes) {
            event->accept();
        } else {
            event->ignore();
            ui->statusbar->clearMessage();
            mCloseSent = false;
        }
    } else {
        event->ignore();
        getRuntime().closeEvent();
        mCloseSent = true;
        ui->statusbar->showMessage(tr("Closing..."));
    }
}

void MainWindow::forceClose()
{
    mForceClosing = true;
    close();
}

void MainWindow::startedRunning(const OplAppInfo& info)
{
    mStatusLabel->setText(tr("Running"));
    mErrMsg = QString();
    mErrDetail = QString();
    delete mReportButton;
    // Don't try to put path in the title bar for things running from resources
    auto path = getRuntime().getNativePath(info.deviceAppPath);
    if (path.startsWith(":")) {
        setWindowFilePath(QString());
    } else {
        setWindowFilePath(path);
    }
    setTitle(info.appName);
    if (!info.icon.isNull()) {
        setWindowIcon(info.icon);
    }
    if (!path.isEmpty()) {
        gApp->addRecentFile(path);
    }
    mAppInfo.reset(new OplAppInfo(info));
}

void MainWindow::pauseStateChanged(bool paused)
{
    mStatusLabel->setText(paused ? tr("Paused") : tr("Running"));
}

void MainWindow::setTitle(const QString& title)
{
    //: %1 is the window title as set by the OPL app
    setWindowTitle(tr("%1 - OpoLua").arg(title));
}

void MainWindow::sizeWindowToFitInterpreter()
{
    QSize sz = sizeHint();
    setMinimumSize(sz);
    setMaximumSize(sz);
}

void MainWindow::onDeviceTypeChanged()
{
    sizeWindowToFitInterpreter();
    bool sibo = getRuntime().isSibo();
    auto device = getRuntime().getDeviceType();
    ui->actionDiamond->setVisible(sibo);
    ui->actionHelpKey->setVisible(sibo);
    ui->actionSeries3->setVisible(sibo);
    ui->actionSeries3c->setVisible(sibo);
    ui->actionSiena->setVisible(sibo);
    ui->actionOsaris->setVisible(!sibo);
    ui->actionSeries5->setVisible(!sibo);
    ui->actionRevo->setVisible(!sibo);
    ui->actionSeries7->setVisible(!sibo);
    ui->actionGeofoxOne->setVisible(!sibo);

    ui->actionSeries3->setChecked(device == psionSeries3);
    ui->actionSeries3c->setChecked(device == psionSeries3c);
    ui->actionSiena->setChecked(device == psionSiena);
    ui->actionOsaris->setChecked(device == oregonOsaris);
    ui->actionSeries5->setChecked(device == psionSeries5);
    ui->actionRevo->setChecked(device == psionRevo);
    ui->actionSeries7->setChecked(device == psionSeries7);
    ui->actionGeofoxOne->setChecked(device == geofoxOne);
}

void MainWindow::runComplete(const QString& errMsg, const QString& errDetail)
{
    if (errMsg.isEmpty()) {
        mStatusLabel->setText(tr("Completed"));
        if (mCloseSent) {
            close();
        }
    } else {
        mStatusLabel->setText(errMsg);
        mReportButton = new QPushButton(tr("Report..."), this);
        mReportButton->setAttribute(Qt::WA_MacSmallSize);
        // Make sure the button doesn't cause the statusbar to increase in height
        ui->statusbar->setMaximumHeight(ui->statusbar->height());
        connect(mReportButton, &QPushButton::clicked, this, &MainWindow::reportIssue);
        ui->statusbar->insertWidget(1, mReportButton);
    }
    mErrMsg = errMsg;
    mErrDetail = errDetail;
    mCloseSent = false;
    mForceClosing = false;
}

void MainWindow::openDialog()
{
    QString file = QFileDialog::getOpenFileName(this, tr("Select OPL app"), QString(), tr("OPL Apps (*.opo *.app *.oplsys *.opa)"));
    // qDebug("open %s", qPrintable(file));

    if (file.isEmpty()) {
        return;
    }

    // qDebug("open %s sys=%s", qPrintable(file), qPrintable(driveForApp(file)));
    openFile(file);
}

QString MainWindow::driveForApp(const QString& appPath)
{
    QFileInfo info(appPath);
    // Figure out what we've got
    QString extension = info.suffix().toLower();
    if (extension == "app") {
        QDir dir(QFileInfo(appPath).absoluteDir());
        dir.cdUp();
        if (dir.dirName().toLower() == "apps") {
            dir.cdUp();
            if (dir.dirName().toLower() == "system") {
                dir.cdUp();
                return dir.absolutePath();
            }
        }
    }

    if (extension == "app" || extension == "opa") {
        QDir dir(QFileInfo(appPath).absoluteDir());
        if (dir.dirName().toUpper() == "APP") {
            dir.cdUp();
            return dir.absolutePath();
        }
    } else if (extension == "oplsys") {
        auto dir = QDir(info.filePath());
        if (!info.isDir()) {
            // ie launch.oplsys
            dir.cdUp();
        }
        auto c = QFileInfo(dir, "c");
        auto m = QFileInfo(dir, "m");
        if (!c.isDir() && m.isDir()) {
            return m.filePath();
        } else {
            return c.filePath();
        }
    }

    return QString();
}

QString MainWindow::manifestForDrive(const QString& drivePath)
{
    QDir dir(QFileInfo(drivePath).dir());
    if (dir.path().endsWith(".oplsys")) {
        auto manifest = QFileInfo(dir, "manifest.json");
        auto launch = QFileInfo(dir, "launch.oplsys");
        if (manifest.isFile() || !launch.isFile()) {
            return manifest.filePath();
        } else {
            return launch.filePath();
        }
    } else {
        return QString();
    }
}

void MainWindow::openWelcome()
{
    auto m = this;
    if (getRuntime().running()) {
        m = new MainWindow();
        m->show();
    }
    OplRuntime& runtime = m->getRuntime();
    runtime.removeAllDrives();
    runtime.setDrive(Drive::C, ":/welcome.oplsys/c");

    runtime.run("C:\\System\\Apps\\Welcome\\Welcome.app");
}

void MainWindow::setDevice(int device)
{
    getRuntime().setDeviceType((DeviceType)device);
    getRuntime().restart();

    updateManifest();
}

void MainWindow::setScale(int scale)
{
    doSetScale(scale);
    updateManifest();
}

void MainWindow::doSetScale(int scale)
{
    ui->actionScale1x->setChecked(scale == 1);
    ui->actionScale2x->setChecked(scale == 2);
    ui->actionScale3x->setChecked(scale == 3);
    ui->actionScale4x->setChecked(scale == 4);
    ui->screen->setScale(scale);
    sizeWindowToFitInterpreter();
}

void MainWindow::installSis()
{
    QString file = QFileDialog::getOpenFileName(this, tr("Select SIS file"), QString(), tr("SIS files (*.sis)"));
    qDebug("open %s", qPrintable(file));
    if (file.isEmpty()) {
        return;
    }
    doInstallSis(file);
}

void MainWindow::doInstallSis(const QString& file)
{
    if (getRuntime().running() && getRuntime().writableMainDrive()) {
        // Install into the same virtual disk (but using a separate runtime and window)
        auto drvPath = getRuntime().mappingForDrive(getRuntime().mainDrive());
        QString sysDir = QFileInfo(drvPath).dir().path();
        auto m = new MainWindow();
        m->getRuntime().setDeviceType(getRuntime().getDeviceType());
        m->show();
        m->getRuntime().runInstaller(file, sysDir);
    } else {
        openFile(file);
    }
}

void MainWindow::importApp()
{
    if (getRuntime().running()) {
        MainWindow* m = new MainWindow();
        m->show();
        m->importApp();
        return;
    }
    auto wizard = new ImportWizard();
    connect(wizard, &ImportWizard::launch, this, &MainWindow::openFile);
    wizard->show();
}

void MainWindow::openFile(const QString& path)
{
    openFileEx(path, false);
}

void MainWindow::openFileEx(const QString& aPath, bool debugger)
{
    // qDebug("MainWindow::openFileEx(%s)", qUtf8Printable(aPath));
    QString path = aPath;
    if (path.endsWith("/")) {
        path.chop(1);
    }

    if (getRuntime().runningLauncherCommand() == "launcher") {
        getRuntime().interruptAndRun([this, path]() {
            openFile(path);
        });
        return;
    } else if (getRuntime().running()) {
        MainWindow* m = new MainWindow();
        m->show();
        m->openFile(path);
        return;
    }
    mManifest.setPath(QString());

    QFileInfo info(path);
    QString extension = info.suffix().toLower();
    getRuntime().removeAllDrives();
    getRuntime().setDrive(Drive::D, getSharedDrive());

    if (extension == "sis") {
        QFileInfo fileInfo(path);
        QDir dir = fileInfo.absoluteDir();
        QString destBase = fileInfo.completeBaseName();
        int i = 0;
        QString dest;
        do {
            dest = QFileInfo(dir, destBase).filePath();
            if (i) {
                dest = dest + QString("-%1").arg(i);
            }
            dest = dest + ".oplsys";
            i++;
        } while (QFileInfo(dest).exists());

        getRuntime().runInstaller(path, dest);
    } else if (extension == "app" || extension == "opa" || extension == "oplsys") {
        QString drive = driveForApp(path);
        if (!drive.isEmpty()) {

            mManifest.setPath(manifestForDrive(drive));
            if (!mManifest.path().isEmpty()) {
                applyManifest();
            }

            auto mainDrv = Drive::C;
            if (drive.endsWith("/m") || extension == "opa") {
                mainDrv = Drive::M;
            }

            getRuntime().setDrive(mainDrv, drive);

            if (debugger) {
                showDebugger();
            }

            QString appPath;
            if (extension == "app" && mainDrv == Drive::C) {
                appPath = QString("C:\\System\\Apps\\") + info.dir().dirName() + "\\" + info.fileName();
            } else if (mainDrv == Drive::M) {
                auto apps = getRuntime().getMDriveApps();
                if (apps.count() == 1) {
                    appPath = apps[0].deviceAppPath;
                }
            } else {
                auto apps = getRuntime().getCDriveApps();
                if (apps.count() == 1) {
                    appPath = apps[0].deviceAppPath;
                }
            }
            if (!appPath.isEmpty()) {
                getRuntime().run(appPath);
            } else {
                getRuntime().runAppSelector();
            }
        } else {
            qDebug("Don't know how to launch %s", qPrintable(path));
        }
    } else {
        getRuntime().setDrive(Drive::D, getSharedDrive());
        getRuntime().runOpo(path);
    // } else {
    //     qDebug("unhandled openFile %s", qPrintable(path));
    }
}

void MainWindow::runInstallerWithSisData(const QString& sourceUrl, const QString& sisName, const QByteArray& data,
    const QString& installPath)
{
    mManifest.setPath(QString());
    // Save URL for later (in installationComplete)
    mManifest.setSourceUrl(sourceUrl);
    getRuntime().runInstaller(sisName, data, installPath);
}

void MainWindow::installationComplete(const QString& sisPath, const QString& sisVersion)
{
    auto path = getRuntime().mappingForDrive(getRuntime().mainDrive());
    Q_ASSERT(!path.isEmpty());
    auto currentUrl = mManifest.sourceUrl(); // Will be set and valid if runInstallerWithSisData was used
    mManifest.setPath(manifestForDrive(path));
    mManifest.setDevice(getRuntime().getDeviceType());
    if (sisPath.isEmpty()) {
        // Restore URL after setPath cleared it
        mManifest.setSourceUrl(currentUrl);
    } else {
        // Get URL from the sisPath (if there is one)
        mManifest.setSourceUrl(getSourceUrlForPath(sisPath));
    }
    mManifest.setAppVersion(sisVersion);
    mManifest.save();
}

void MainWindow::updateManifest()
{
    if (mManifest.path().isEmpty() || !getRuntime().writableMainDrive()) {
        return;
    }

    // Migrate launch.oplsys -> manifest.json if necessary
    QFileInfo inf(mManifest.path());
    if (inf.fileName() == "launch.oplsys") {
        auto newp = QFileInfo(inf.dir(), "manifest.json").filePath();
        qDebug("Migrating manifest from %s to %s", qPrintable(mManifest.path()), qPrintable(newp));
        mManifest.setPath(newp);
        QFile f(mManifest.path());
        f.remove();
    }

    mManifest.setDevice(getRuntime().getDeviceType());
    mManifest.setScale(ui->screen->getScale());
    mManifest.save();

#if !defined(Q_OS_MACOS)
    // Mac is the only OS with bundle support
    QFile launcherFile(QFileInfo(inf.dir(), "launch.oplsys").filePath());
    if (!launcherFile.exists()) {
        (void)launcherFile.open(QFile::WriteOnly);
        launcherFile.close();
    }
#endif
}

void MainWindow::applyManifest()
{
    if (!mManifest.load()) {
        return;
    }
    getRuntime().setDeviceType(mManifest.device());
    doSetScale(mManifest.scale());
}

QString MainWindow::getSharedDrive()
{
    QDir dir(QStandardPaths::writableLocation(QStandardPaths::GenericDataLocation) + "/opolua");
    dir.mkpath("SharedDrive");
    dir.cd("SharedDrive");
    return dir.path();
}

void MainWindow::newWindow()
{
    auto m = new MainWindow();
    m->showLauncher();
}

void MainWindow::showLauncher()
{
    show();
    getRuntime().runLauncher();
}

void MainWindow::openSharedFolder()
{
    auto path = getSharedDrive();
    QDesktopServices::openUrl(QUrl::fromLocalFile(path));
}

void MainWindow::updateRecents(const QStringList& recentFiles)
{
    qDeleteAll(ui->menuOpenRecent->actions());
    if (recentFiles.isEmpty()) {
        ui->menuOpenRecent->addAction(tr("No recent files"))->setEnabled(false);
        return;
    }

    for (int i = 0; i < recentFiles.count(); i++) {
        const auto& path = recentFiles[i];
        // qDebug("recent: %s", qPrintable(path));
        QAction* action = ui->menuOpenRecent->addAction(path);
        action->setData(path);
        if (i == 0) {
#ifdef Q_OS_MACOS
            action->setShortcut(QString("Ctrl+Shift+T"));
#else
            action->setShortcut(QString("Ctrl+Alt+T"));
#endif
        }
        connect(action, &QAction::triggered, this, [this, path]() { openFile(path); });
    }
}

void MainWindow::dragEnterEvent(QDragEnterEvent *event)
{
    if (event->mimeData()->hasUrls()) {
        auto urls = event->mimeData()->urls();
        if (urls.count() == 1 && urls[0].isLocalFile() && urls[0].fileName().toLower().endsWith(".sis")) {
            event->acceptProposedAction();
        }
    }
}

void MainWindow::dropEvent(QDropEvent *event)
{
    Q_ASSERT(event->mimeData()->hasUrls());
    event->acceptProposedAction();
    auto path = event->mimeData()->urls()[0].toLocalFile();
    doInstallSis(path);
}

void MainWindow::onSpeedChanged()
{
    auto speed = getRuntime().getSpeed();
    QString speedStr;
    switch (speed) {
    case 1:
        speedStr = tr("Slowest");
        break;
    case 2:
        speedStr = tr("Slower");
        break;
    case 3:
        speedStr = tr("Slow");
        break;
    case 4:
        speedStr = tr("Tardy");
        break;
    case 5:
        speedStr = tr("Default");
        break;
    case 6:
        speedStr = tr("Snappy");
        break;
    case 7:
        speedStr = tr("Fast");
        break;
    case 8:
        speedStr = tr("Faster");
        break;
    case 9:
        speedStr = tr("Fastest");
        break;
    default:
        break;
    }

    ui->actionSpeed->setText(tr("Speed: %1 (%2)").arg(speedStr).arg(speed));
    mSpeedLabel->setText(tr("Speed: %1").arg((int)speed));
}

QString MainWindow::getSourceUrlForPath(const QString& path)
{
    QString result;
#if defined(Q_OS_MACOS)
    auto p = QDir::toNativeSeparators(path);
    auto buf = CFDataCreateMutable(NULL, 0);
    CFDataSetLength(buf, 2048);
    auto ret = getxattr(p.toUtf8().data(), "com.apple.metadata:kMDItemWhereFroms",
        CFDataGetMutableBytePtr(buf), CFDataGetLength(buf), 0, 0);
    if (ret > 0) {
        CFDataSetLength(buf, ret);
        auto props = CFPropertyListCreateWithData(NULL, buf, kCFPropertyListImmutable, NULL, NULL);
        if (props && CFGetTypeID(props) == CFArrayGetTypeID()) {
            auto arr = (CFArrayRef)props;
            if (CFArrayGetCount(arr) > 0) {
                auto val = CFArrayGetValueAtIndex(arr, 0);
                if (CFGetTypeID(val) == CFStringGetTypeID()) {
                    result = QString::fromCFString((CFStringRef)val);
                }
            }
        }

        CFRelease(props);
    }
    CFRelease(buf);
#elif defined(Q_OS_WIN)
    QSettings info(path + ":Zone.Identifier", QSettings::IniFormat);
    result = info.value("ZoneTransfer/HostUrl").toString();
#else
    // I don't think there's any (standard) way this is done on Linux?
    Q_UNUSED(path);
#endif
    return result;
}

void MainWindow::reportIssue()
{
    QUrl githubUrl("https://github.com/inseven/opolua/issues/new", QUrl::StrictMode);
    QString title;
    if (mAppInfo && !mAppInfo->appName.isEmpty()) {
        title = QString("[%1]").arg(mAppInfo->appName);
    }
    if (!mErrMsg.isEmpty()) {
        if (!title.isEmpty()) {
            title = title + " ";
        }
        title += mErrMsg;
    }
    auto description = QString(R"(## Description

_Please provide details of the program you were running, and what you were doing when you encountered the error._

## Metadata

| Key | Value |
| --- | --- |
| **App name** | %1 |
| **UID** | %2 |
| **Version** | %4 |
| **Source URL** | %5 |
| **Device** | %3 |
)");
    description = description
        .arg((mAppInfo && !mAppInfo->appName.isEmpty()) ? mAppInfo->appName : QString("*unknown*"))
        .arg((mAppInfo && mAppInfo->uid != 0) ? QString("0x%1").arg(mAppInfo->uid, 0, 16) : "*unknown*")
        .arg(OplRuntime::deviceTypeToString(getRuntime().getDeviceType()))
        .arg(!mManifest.appVersion().isEmpty() ? mManifest.appVersion() : QString("*unknown*"))
        // Do the URL last because it could itself have %N sequences in...
        .arg(mManifest.sourceUrl().isEmpty() ? "*unknown*" : mManifest.sourceUrl());

    if (!mErrDetail.isEmpty()) {
        description = QString("%1\n\n## Details\n\n```\n%2\n```").arg(description, mErrDetail);
    }

    qDebug("Submitting report description: %s", qPrintable(description));
    QUrlQuery query;
    query.addQueryItem("title", QUrl::toPercentEncoding(title));
    query.addQueryItem("body", QUrl::toPercentEncoding(description));
    githubUrl.setQuery(query);
    QDesktopServices::openUrl(githubUrl);
}

void MainWindow::openSoftwareIndexWizard()
{
    auto wizard = new SoftwareIndexWizard();
    wizard->show();
}

void MainWindow::openSoftwareIndexUrl()
{
    QUrl indexUrl("https://software.psion.community/", QUrl::StrictMode);
    QDesktopServices::openUrl(indexUrl);
}

void MainWindow::showDebugger()
{
    if (!mDebugWindow) {
        getRuntime().setIgnoreFocusEvents(true);
        QVariant debuggerInfo;
        if (mManifest.debuggerInfo().isObject()) {
            debuggerInfo = mManifest.debuggerInfo().toVariant();
        }
        mDebugWindow = new DebuggerWindow(ui->screen->getRuntime(), debuggerInfo);
        mDebugWindow->move(pos() + QPoint(100, 100));
        connect(mDebugWindow, &DebuggerWindow::debuggerConfigChanged, this, &MainWindow::onDebuggerConfigChanged);
    }
    mDebugWindow->show();
    mDebugWindow->raise();
    mDebugWindow->activateWindow();
}

void MainWindow::onDebuggerConfigChanged()
{
    if (!mManifest.path().isEmpty()) {
        auto config = mDebugWindow->getDebuggerConfig();
        mManifest.setDebuggerInfo(QJsonValue::fromVariant(config));
        mManifest.save();
    }
}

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

#include "oplruntime.h"

#include "filesystem.h"
#include "luasupport.h"
#include "oplkeycode.h"
#include "asynchandle.h"
#include "oplfns.h"

#include <QCoreApplication>
#include <QDebug>
#include <QDirIterator>
#include <QEvent>
#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonValue>
#include <QSysInfo>
#include <QTimer>

#include <time.h>

#ifdef Q_OS_WIN
#define timegm _mkgmtime
#endif

void dumpStack(lua_State *L, const char* where);

#ifdef QT_NO_DEBUG

#define CHECK_STACK_BALANCED(L)
#define CHECK_STACK_ON_RETURN(L, diff)

#else

class StackChecker
{
public:
    StackChecker(lua_State* L, int top, const char* fn) : L(L), top(top), fn(fn) {}
    ~StackChecker() {
        if (lua_gettop(L) != top) {
            qDebug("Expected top: %d actual %d", top, lua_gettop(L));
            dumpStack(L, "StackChecker");
        }
        Q_ASSERT_X(lua_gettop(L) == top, fn, "Stack top not correct on function exit");
    }

private:
    lua_State *L;
    int top;
    const char* fn;
};

#define CONCAT_INNER(x, y) x ## y
#define CONCAT(x,y) CONCAT_INNER(x, y)
#define CHECK_STACK_BALANCED(L) \
    StackChecker CONCAT(_stackcheck_, __LINE__) (L, lua_gettop(L), __PRETTY_FUNCTION__)
#define CHECK_STACK_ON_RETURN(L, diff) \
    StackChecker CONCAT(_stackcheck_, __LINE__) (L, lua_gettop(L) diff, __PRETTY_FUNCTION__)

#endif // QT_NO_DEBUG

// Technically this asserts that the current thread is the same as the one the OplRuntime object belongs to, which is
// the thing that matters from OplRuntime's point of view (and generally that will always be the main thread).
#define ASSERT_MAIN_THREAD() Q_ASSERT(QThread::currentThread() == thread())

struct Completion {
    AsyncHandle::Type type;
    uint32_t ref;
    int code;
    QByteArray data;
};

class EventRequest : public AsyncHandle
{
public:
    EventRequest(int ref, bool aconsume, bool akeyfilter)
        : AsyncHandle(nullptr, ref, AsyncHandle::event)
        , consume(aconsume)
        , keyfilter(akeyfilter)
    {
    }

    bool consume;
    bool keyfilter;
};

void dumpStack(lua_State *L, const char* where)
{
    const int n = lua_gettop(L);
    qDebug("%s stack size: %d", where, n);
    for (int i = 1; i <= n; i++) {
        qDebug("%d: %s", i, luaL_tolstring(L, i, nullptr));
        lua_pop(L, 1); // The thing pushed by tolstring
    }
}

bool OplRuntime::Event::isKeyEvent() const
{
    return (code & 0x400) == 0;
}

OplRuntime::OplRuntime(QObject *parent)
    : QObject(parent)
    , mThread(nullptr)
    , mDeviceType(psionSeries5)
    , mIgnoreOpoEra(false)
    , mCallEvent(nullptr)
    , mEventRequest(nullptr)
    , mWaiting(false)
    , mInterrupted(false)
    , mPaused(false)
    , mDebugging(false)
    , mBreakOnErr(false)
    , mStepMode(NotStepping)
    , mSteppingLevel(0)
    , mCurrentLevel(0)
    , mSpeed(Fastest)
    , mDebugInfo{}
    , mRuntimeRef(LUA_NOREF)
    , mInfoWinId(0)
    , mBusyWinId(0)
    , mCursorDrawn(false)
    , mEscapeOn(true)
    , mIgnoreFocusEvents(false)
    , mHasBackgrounded(false)
    , mHeapCheckEnabled(false)
{
    mStringCodec = codecForEra("epoc32");
    mFs.reset(new FileSystemIoHandler(*mStringCodec));
    mConfig["locale"] = "en_GB";
    mConfig["clockFormat"] = "0";
    mConfig["machineName"] = "OpoLua Qt";

    L = luaL_newstate();
    luaL_requiref(L, LUA_GNAME, luaopen_base, 1);
    luaL_requiref(L, LUA_LOADLIBNAME, luaopen_package, 1);
    luaL_requiref(L, LUA_TABLIBNAME, luaopen_table, 1);
    luaL_requiref(L, LUA_IOLIBNAME, luaopen_io, 1);
    luaL_requiref(L, LUA_OSLIBNAME, luaopen_os, 1);
    luaL_requiref(L, LUA_STRLIBNAME, luaopen_string, 1);
    luaL_requiref(L, LUA_MATHLIBNAME, luaopen_math, 1);
    luaL_requiref(L, LUA_UTF8LIBNAME, luaopen_utf8, 1);
    luaL_requiref(L, LUA_DBLIBNAME, luaopen_debug, 1);
    lua_settop(L, 0);

    configureLuaResourceSearcher(L);

    if (::dofile(L, ":/lua/init.lua")) {
        qFatal("Couldn't load init.lua, something is really broken");
    }

    lua_pushlightuserdata(L, this);
    lua_pushcclosure(L, printHandler_s, 1);
    lua_setglobal(L, "doprint");

    lua_newtable(L);
    lua_setfield(L, LUA_REGISTRYINDEX, "requests");

    mLastOpTime.start();

    connect(this, &OplRuntime::runComplete, this, &OplRuntime::updateDebugInfoOnRunComplete);
}

void OplRuntime::pushIohandler()
{
    mFs->makeFsIoHandlerBridge(L);

    luaL_Reg funcs[] = {
        IOHANDLER_FN(asyncRequest),
        IOHANDLER_FN(cancelRequest),
        IOHANDLER_FN(checkCompletions),
        IOHANDLER_FN(createBitmap),
        IOHANDLER_FN(createWindow),
        IOHANDLER_FN(draw),
        IOHANDLER_FN(debugEvent),
        IOHANDLER_FN(getConfig),
        IOHANDLER_FN(getDeviceInfo),
        IOHANDLER_FN(getTime),
        IOHANDLER_FN(graphicsop),
        IOHANDLER_FN(keysDown),
        IOHANDLER_FN(opsync),
        IOHANDLER_FN(system),
        IOHANDLER_FN(setConfig),
        IOHANDLER_FN(setEra),
        IOHANDLER_FN(testEvent),
        IOHANDLER_FN(textEditor),
        IOHANDLER_FN(utctime),
        IOHANDLER_FN(waitForAnyRequest),
        { nullptr, nullptr }
    };
    lua_pushlightuserdata(L, this);
    luaL_setfuncs(L, funcs, 1);
}

static int searcher(lua_State *L)
{
    QString name = QString(":/lua/") + QString(lua_tostring(L, 1)).replace(".", "/") + ".lua";
    int err = load(L, name);
    if (err == LUA_ERRFILE) {
        lua_pushfstring(L, "no file '%s'", qPrintable(name));
        return 1;
    } else if (err) {
        return lua_error(L);
    }
    pushValue(L, name);
    return 2;
}

void OplRuntime::configureLuaResourceSearcher(lua_State *L)
{
    lua_getglobal(L, "package");
    lua_getfield(L, -1, "searchers"); // orig searchers
    lua_createtable(L, 1, 0); // newsearchers
    lua_rawgeti(L, -2, 1); // package.searchers[1]
    lua_rawseti(L, -2, 1); // newsearchers[1] = package.searchers[1]

    lua_pushcfunction(L, searcher);
    lua_rawseti(L, -2, 2);

    lua_setfield(L, -3, "searchers");
    lua_pop(L, 2); // orig searchers, package
}

int OplRuntime::dofile(lua_State *L)
{
    auto path = luaL_checkstring(L, 1);
    int err = ::dofile(L, path);
    if (err) {
        return luaL_error(L, "Cannot open %s", path);
    } else {
        return 0;
    }
}

void OplRuntime::setDeviceType(DeviceType type)
{
    // qDebug("setDeviceType %s -> %s", qPrintable(deviceTypeToString(mDeviceType)), qPrintable(deviceTypeToString(type)));
    mDeviceType = type;

    // In case we are switching families, remove any inappropriate main drive mapping
    mFs->removeMapping(isSibo() ? 'C' : 'M');

    switch (mDeviceType) {
    case psionSeries3:
    case psionSeries3c:
    case psionSiena:
        // There isn't a Z drive per se.
        mFs->removeMapping('Z');
        break;
    case psionRevo:
        mFs->addMapping('Z', QDir(":/psion-revo/z"), false);
        break;
    case oregonOsaris:
        mFs->addMapping('Z', QDir(":/oregon-osaris/z"), false);
        break;
    case psionSeries7:
    case geofoxOne:
        mFs->addMapping('Z', QDir(":/psion-series-7/z"), false);
        break;
    case psionSeries5:
        mFs->addMapping('Z', QDir(":/psion-series-5/z"), false);
        break;
    }
    emit deviceTypeChanged();
}

void OplRuntime::setIgnoreOpoEra(bool flag)
{
    mIgnoreOpoEra = flag;
}

DeviceType OplRuntime::getDeviceType() const
{
    return mDeviceType;
}

void OplRuntime::setDrive(Drive drive, const QString& path)
{
    if (path.isEmpty()) {
        mFs->removeMapping((char)drive);
    } else {
        // Assume any path that's not a resource should be writable
        QDir dir(path);
        bool writable = !dir.absolutePath().startsWith(":");
        mFs->addMapping((char)drive, dir, writable);
    }
}

void OplRuntime::removeAllDrives()
{
    mFs->removeAllMappings();
}

QString OplRuntime::getNativePath(const QString& devicePath) const
{
    return mFs->getNativePath(devicePath);
}

QString OplRuntime::mappingForDrive(Drive drive) const
{
    return mFs->mappingForDrive((char)drive);
}

QSize OplRuntime::screenSize() const
{
    int w = 0;
    int h = 0;
    oplGetScreenSize(mDeviceType, &w, &h);
    return QSize(w, h);
}

OplRuntime::~OplRuntime()
{
    if (mThread && mThread->isRunning()) {
        disconnect(mThread, &QThread::finished, this, &OplRuntime::onThreadExited); // just in case
        interrupt();
        mThread->wait();
        delete mThread;
        mThread = nullptr;
    }
    lua_close(L);
    delete mEventRequest;
}

static int KStopErr = -999;

static void stop(lua_State *L, lua_Debug *)
{
    qDebug("Stop hook called, exiting interpreter with error(KStopErr)");
    lua_sethook(L, nullptr, 0, 0);
    lua_pushinteger(L, KStopErr);
    lua_error(L);
}

static int traceHandler(lua_State *L)
{
    lua_settop(L, 1);
    if (lua_type(L, 1) != LUA_TTABLE) {
        // Create a table
        lua_newtable(L);
        lua_insert(L, 1);
        // We might get a raw number-as-leave-code if for eg we're running something in launcher.lua
        if (lua_type(L, -1) == LUA_TNUMBER) {
            int err = lua_tointeger(L, -1);
            lua_pop(L, 1);
            lua_pushfstring(L, "Epoc error %d", err);
        } else if (lua_type(L, -1) != LUA_TSTRING) {
            lua_pop(L, 1);
            lua_pushstring(L, "(No error message)");
        }
        lua_setfield(L, 1, "msg");
    }

    // Position 1 is now definitely a table. See if needs a stacktrace.
    if (lua_getfield(L, 1, "luaStack") == LUA_TNIL) {
        luaL_traceback(L, L, nullptr, 1);
        lua_setfield(L, 1, "luaStack");
    }
    lua_pop(L, 1); // luaStack
    return 1;
}

// The basic traceback for things that only throw strings
static int traceback(lua_State* L)
{
    luaL_traceback(L, L, lua_tostring(L, 1), 1);
    return 1;
}

// Lives on the stack of the Lua thread (thus owned by it)
struct MainThreadCall
{
    MainThreadCall(std::function<int(void)> fn)
        : function(fn)
        , ret(0)
    {}

    int wait() {
        semaphore.acquire();
        return ret;
    }
    void callAndSignal() {
        ret = function();
        semaphore.release();
    }
    void interrupt() {
        ret = KStopErr;
        semaphore.release();
    }

private:
    QSemaphore semaphore;
    std::function<int(void)> function;
    int ret;
};

// Owned by the main thread
class MainThreadEvent : public QEvent {
public:
    MainThreadEvent(MainThreadCall* call)
        : QEvent(QEvent::User)
        , call(call)
    {}

    MainThreadCall* call;
};

void OplRuntime::interrupt()
{
    interruptAndRun(nullptr);
}

void OplRuntime::interruptAndRun(std::function<void(void)> runNextFn)
{
    setEscape(true);
    if (!running()) {
        if (runNextFn) {
            runNextFn();
        }
        return;
    }
    mRunNextFn = [this, runNextFn] {
        lua_settop(L, 0);
        if (runNextFn) {
            runNextFn();
        } else {
            emit runComplete(QString(), QString());
        }
    };
    lua_sethook(L, stop, LUA_MASKCALL | LUA_MASKRET | LUA_MASKLINE | LUA_MASKCOUNT, 1);
    mMutex.lock();
    mInterrupted = true;
    bool wasPaused = mPaused;
    mPaused = false;
    mDebugInfo.paused = false;
    if (mCallEvent && mCallEvent->call) {
        mCallEvent->call->interrupt();
        mCallEvent->call = nullptr;
    }
    unlockAndSignalIfWaiting();
    if (wasPaused) {
        emit pauseStateChanged(false);
        emit debugInfoUpdated();
    }
}

void OplRuntime::restart()
{
    auto prevRunNextFn = mRunNextFn;
    auto fn = [this, prevRunNextFn]() {
        mPaused = false;
        lua_settop(L, 0);
        lua_getfield(L, LUA_REGISTRYINDEX, "restartArgs");
        lua_rawgeti(L, 1, 0);
        int nargs = lua_tointeger(L, -1);
        lua_pop(L, 1);
        for (int i = 1; i <= nargs; i++) {
            lua_rawgeti(L, 1, i);
        }
        lua_remove(L, 1);
        // dumpStack(L, "restart");

        mRunNextFn = prevRunNextFn;
        startThread();
    };

    if (running()) {
        interruptAndRun(fn);
        // will result in fn() being re-called from onThreadExited
    } else {
        fn();
    }
}

QString OplRuntime::deviceTypeToString(DeviceType type)
{
    return oplGetDeviceName(type);
}

DeviceType OplRuntime::toDeviceType(const QString& device)
{
    auto result = oplGetDeviceFromName(device.toUtf8().data());
    if (result == -1) {
        qWarning("Unknown device type %s", qPrintable(device));
        return psionSeries5;
    } else {
        return (DeviceType)result;
    }
}

bool OplRuntime::isSiboDeviceType(DeviceType type)
{
    return oplIsSiboDevice(type);
}

bool OplRuntime::isSibo() const
{
    return isSiboDeviceType(mDeviceType);
}

int OplRuntime::getDeviceInfo(lua_State* L)
{
    auto sz = screenSize();
    auto typeStr = deviceTypeToString(mDeviceType);
    lua_pushinteger(L, sz.width());
    lua_pushinteger(L, sz.height());
    lua_pushinteger(L, oplGetScreenMode(mDeviceType));
    pushValue(L, typeStr);
    return 4;
}

bool OplRuntime::running() const
{
    return mThread != nullptr;
}

bool OplRuntime::writableMainDrive() const
{
    return mFs->isWritable((char)mainDrive());
}

Drive OplRuntime::mainDrive() const
{
    return isSibo() ? Drive::M : Drive::C;
}

void OplRuntime::setEscape(bool flag) {
    if (flag != mEscapeOn) {
        mEscapeOn = flag;
        emit escapeStateChanged(mEscapeOn);
    }
}

void OplRuntime::run(const QDir& cDrive, const QString& devicePath)
{
    mFs->addMapping('C', cDrive, !cDrive.absolutePath().startsWith(":"));
    run(devicePath);
}

void OplRuntime::run(const QString& devicePath)
{
    mLauncherCmd.clear();
    pushRunParams(devicePath);
    startThread();
}

// This exists to behave the same as the static fn runtime.runOpo() (so as to be compatible with how pushRunParams and
// restartArgs work), but actually instantiate a Runtime object and capture a ref to it before calling Runtime:run()
int OplRuntime::runOpoHelper(lua_State* L)
{
    // Stack is mDeviceOpoPath, iohandler

    require(L, "runtime");
    rawgetfield(L, -1, "newRuntimeWithFile");
    lua_remove(L, -2); // runtime
    lua_insert(L, 1); // stack now newRuntimeWithFile, mDeviceOpoPath, iohandler

    lua_call(L, 2, 1);

    Q_ASSERT(lua_type(L, -1) == LUA_TTABLE);
    lua_pushvalue(L, -1);
    mRuntimeRef = luaL_ref(L, LUA_REGISTRYINDEX);
    Q_ASSERT(lua_gettop(L) == 1);

    if (mHeapCheckEnabled || (mPendingSetHeapCheck.has_value() && *mPendingSetHeapCheck)) {
        doSetHeapCheck(L, true);
    }

    int t = luaL_getmetafield(L, 1, "run");
    Q_ASSERT(t == LUA_TFUNCTION);
    lua_insert(L, 1); // Move run before runtime obj
    lua_pushnil(L); // procName
    lua_call(L, 2, 0);
    return 0;
}

void OplRuntime::pushRunParams(const QString& devicePath)
{
    luaL_unref(L, LUA_REGISTRYINDEX, mRuntimeRef); // In case there's an old one lying around
    mRuntimeRef = LUA_NOREF;

    lua_settop(L, 0);
    mDeviceOpoPath = devicePath;
    setDeviceType(mDeviceType); // Re-configures Z drive mapping if necessary

    lua_pushlightuserdata(L, this);
    lua_pushcclosure(L, runOpoHelper_s, 1);
    pushValue(L, mDeviceOpoPath);
    pushIohandler();
}

void OplRuntime::startThread()
{
    // The stack of L is now set up for threadFn to use
    // dumpStack(L, "startThread");

    // Set restartArgs
    int nargs = lua_gettop(L);
    lua_newtable(L);
    lua_pushinteger(L, nargs);
    lua_rawseti(L, -2, 0);
    for (int i = 1; i <= nargs; i++) {
        lua_pushvalue(L, i);
        lua_rawseti(L, -2, i);
    }
    lua_setfield(L, LUA_REGISTRYINDEX, "restartArgs");
    Q_ASSERT(lua_gettop(L) == nargs);

    Q_ASSERT(mThread == nullptr);
    mThread = QThread::create(threadFn, this);
    mThread->setParent(this);
    connect(mThread, &QThread::finished, this, &OplRuntime::onThreadExited);

    if (mScreen) {
        mScreen->init();
    }
    updateDebugInfoOnRunComplete(); // Not exactly the right name but does the right thing, signalling empty debug info

    // Runtime always starts out escapable
    setEscape(true);

    mHasBackgrounded = false;
    mSteppingLevel = 0;
    mCurrentLevel = 1;

    emit startedRunning(mDeviceOpoPath.isEmpty() ? QString() : mFs->getNativePath(mDeviceOpoPath));

    mThread->start();
    // L is now owned by mThread
}

void OplRuntime::runOpo(const QString& path)
{
    // guh, kinda need to know the right device type in advance so we can select the appropriate drive, otherwise it'll
    // risk getting nuked if a corrective device switch happens subsequently.
    bool isSiboFormat = opoIsSibo(path);
    if (isSiboFormat != isSibo() && !mIgnoreOpoEra) {
        setDeviceType(isSiboFormat ? psionSeries3c : psionSeries5);
    }
    auto drv = (char)mainDrive();
    mFs->addSimulatedDrive(drv, {path});
    pushRunParams(QString("%1:\\%2").arg(drv).arg(QFileInfo(path).fileName()));
    startThread();
}

// This fn overwrites the filesystem mappings
void OplRuntime::runInstaller(const QString& file, const QString& sysDir)
{
    doRunInstaller(file, QByteArray(), sysDir, QString());
}

void OplRuntime::runInstaller(const QString& fileName, const QByteArray& sisData, const QString& sysDir)
{
    doRunInstaller(fileName, sisData, sysDir, QString());
}


void OplRuntime::setDeviceTypeFromSisInfo(const std::optional<SisInfo>& sisinfo)
{
    // Pre-parse the SIS file so we can set the initial device type to the correct era, if necessary
    if (sisinfo.has_value()) {
        bool epoc16 = (sisinfo->target == SisInfo::Epoc16);
        if (epoc16 != isSibo()) {
            setDeviceType(epoc16 ? psionSeries3c : psionSeries5);
        }
    }
}

void OplRuntime::doRunInstaller(const QString& file, const QByteArray& sisData, const QString& sysDir, const QString& lang)
{
    Q_ASSERT(!running());

    setDeviceTypeFromSisInfo(getSisInfo(file));

    mLauncherCmd = "installSis";
    mFs->removeAllMappings();

    // If sisData is provided, 'file' is just considered a name hint
    if (sisData.isEmpty()) {
        mFs->addSimulatedDrive('I', {file});
    }

    QString drive = QString("%1").arg((char)mainDrive());
    QString drvPath = QFileInfo(QDir(sysDir), drive.toLower()).filePath();
    mFs->addMapping((char)mainDrive(), drvPath, true);
    lua_settop(L, 0);
    require(L, "runtime");
    lua_getfield(L, -1, "runLauncherCmd");
    lua_remove(L, -2); // runtime
    pushIohandler();
    pushValue(L, mLauncherCmd); // "installSis"
    pushValue(L, file); // hostPath
    if (sisData.isEmpty()) {
        pushValue(L, QString("I:\\" + QFileInfo(file).fileName())); // devicePath
        lua_pushnil(L); // sisData
    } else {
        lua_pushnil(L); // devicePath
        pushValue(L, sisData); // sisData
    }

    pushValue(L, sysDir); // hostDest
    pushValue(L, drive); // drive
    if (!lang.isEmpty()) {
        pushValue(L, lang);
    }
    mRunNextFn = [this, file, sisData, sysDir]() {
        mFs->removeMapping('I');
        if (lua_type(L, -1) != LUA_TTABLE) {
            emit runComplete(QString(), QString());
            return;
        }
        auto launch = to_string(L, -1, "launch");
        auto changeDevice = to_string(L, -1, "setdevice");
        auto sisVersion = to_string(L, -1, "version");

        if (!changeDevice.isEmpty()) {
            auto lang = to_string(L, -1, "lang");
            lua_pop(L, 1);
            setDeviceType(toDeviceType(changeDevice));
            doRunInstaller(file, sisData, sysDir, lang);
            return;
        }

        lua_pop(L, 1);
        QString fileNameForInstallComplete;
        if (sisData.isEmpty()) {
            fileNameForInstallComplete = file;
        }
        emit installationComplete(fileNameForInstallComplete, sisVersion);
        if (!launch.isEmpty()) {
            pushRunParams(launch);
            startThread();
        } else {
            emit runComplete(QString(), QString());
        }
    };
    startThread();
}

std::optional<SisInfo> OplRuntime::getSisInfo(const QString& nativePath)
{
    QFile f(nativePath);
    if (!f.open(QFile::ReadOnly)) {
        qWarning("Failed to open file %s", qPrintable(nativePath));
        return std::nullopt;
    }
    auto data = f.readAll();
    f.close();
    return doGetSisInfo(data);
}

std::optional<SisInfo> OplRuntime::doGetSisInfo(const QByteArray& sisFileData)
{
    Q_ASSERT(!running());
    CHECK_STACK_BALANCED(L);
    require(L, "sis");
    rawgetfield(L, -1, "parseSisFile");
    pushValue(L, sisFileData);
    auto err = pcall(1, 1);
    if (err) {
        qWarning("Failed to parse sis file: %s", qPrintable(*err));
        lua_pop(L, 1); // sis
        return std::nullopt;
    }

    rawgetfield(L, -2, "makeManifest");
    lua_insert(L, -2);
    err = pcall(1, 1);
    if (err) {
        qWarning("Error from makeManifest! %s", qPrintable(*err));
        lua_pop(L, 1); // sis
        return std::nullopt;
    }

    SisInfo result{};
    result.target = to_enum(L, -1, "target", { "epoc16", "epoc32" }, SisInfo::Epoc32);
    if (rawgetfield(L, -1, "version") == LUA_TTABLE) {
        result.versionMajor = to_intt<uint16_t>(L, -1, "major");
        result.versionMinor = to_intt<uint16_t>(L, -1, "minor");
    }
    lua_pop(L, 1); // version

    if (rawgetfield(L, -1, "languages") == LUA_TTABLE) {
        for (int i = 1; ; i++) {
            lua_rawgeti(L, -1, i);
            auto str = lua_tostring(L, -1);
            lua_pop(L, 1); // str
            if (!str) {
                break;
            }
            result.languages.append(str);
        }
    }
    lua_pop(L, 1); // languages

    if (rawgetfield(L, -1, "name") == LUA_TTABLE) {
        lua_pushnil(L);
        while (lua_next(L, -2) != 0) {
            // key at -2, value at -1
            result.name[lua_tostring(L, -2)] = lua_tostring(L, -1);
            lua_pop(L, 1); // pop val, keep key for next iter
        }
    }
    lua_pop(L, 3); // name, manifest, sis

    return result;
}

void OplRuntime::runLauncher()
{
    Q_ASSERT(mThread == nullptr);
    mLauncherCmd = "launcher";
    mFs->addSimulatedDrive('C', {":/welcome.oplsys/c/System/Apps/Welcome/icons_color.mbm"});
    lua_settop(L, 0);
    require(L, "runtime");
    lua_getfield(L, -1, "runLauncherCmd");
    lua_remove(L, -2); // runtime
    pushIohandler();
    pushValue(L, mLauncherCmd);
    pushValue(L, QSysInfo::productType());
    startThread();
}

void OplRuntime::runAppSelector()
{
    Q_ASSERT(mThread == nullptr);
    mLauncherCmd = "selectApp";
    lua_settop(L, 0);
    require(L, "runtime");
    lua_getfield(L, -1, "runLauncherCmd");
    lua_remove(L, -2); // runtime
    pushIohandler();
    pushValue(L, mLauncherCmd);
    mRunNextFn = [this]() {
        if (lua_type(L, -1) != LUA_TSTRING) {
            qDebug("No response!");
            return;
        }
        QString path(lua_tostring(L, -1));
        lua_pop(L, 1);
        pushRunParams(path);
        startThread();
    };
    startThread();
}

void OplRuntime::threadFn(OplRuntime* self)
{
    auto L = self->L;

    lua_pushcfunction(L, traceHandler);
    lua_insert(L, 1);
    // stack should now be:
    // 1: traceHandler
    // 2: function to call
    // 3-top: arguments
    // dumpStack(L, "threadFn");
    Q_ASSERT(lua_type(L, 1) == LUA_TFUNCTION);
    Q_ASSERT(lua_type(L, 2) == LUA_TFUNCTION);
    self->mRet = lua_pcall(L, lua_gettop(L) - 2, 1, 1);
    lua_sethook(L, nullptr, 0, 0); // in case of interrupt()
}

void OplRuntime::onThreadExited()
{
    setEscape(true);
    QString errmsg, errdetail;
    if (mRet) {
        lua_getfield(L, -1, "msg");
        errmsg = lua_tostring(L, -1);
        lua_pop(L, 1);
        errdetail = errmsg;
        if (lua_getfield(L, -1, "opoStack") == LUA_TSTRING) {
            errdetail = errdetail + "\n" + lua_tostring(L, -1);
        }
        lua_pop(L, 1);
        if (lua_getfield(L, -1, "luaStack") == LUA_TSTRING) {
            errdetail = errdetail + "\n" + lua_tostring(L, -1);
        }
        lua_pop(L, 1);
        mRet = LUA_OK;
    }
    delete mThread;
    mThread = nullptr;

    mPendingCompletions.clear();
    mInterrupted = false;
    for (AsyncHandle* h : mPendingRequests) {
        delete h;
    }
    mPendingRequests.clear();
    mEvents.clear();
    // TODO hmm should really clear the Lua registry of pending requests...
    mEventRequest = nullptr;

    mInfoWinHideTimer.reset();
    mBusyWinShowTimer.reset();
    mCursorTimer.reset();

    qDebug("Runtime exited with: msg='%s' detail='%s'", qPrintable(errmsg), qPrintable(errdetail));

    auto fn = mRunNextFn;
    if (fn) {
        mRunNextFn = nullptr;
        fn();
    } else {
        lua_settop(L, 0);
        emit runComplete(errmsg, errdetail);
    }
}

void OplRuntime::updateDebugInfoOnRunComplete()
{
    // This is such a hack around the fact that runComplete is emitted from a bunch of places to the point where it's
    // easier just to hook up this slot internally to deal with keeping debug info consistent
    if (mDebugging) {
        mDebugInfo = {};
        emit debugInfoUpdated();
    }
}

int OplRuntime::call(std::function<int(void)> fn)
{
    // Calls fn on the main thread, then blocks until the main thread calls the function
    // qDebug("+call");
    mMutex.lock();
    Q_ASSERT(mCallEvent == nullptr);
    if (mInterrupted) {
        mMutex.unlock();
        lua_pushinteger(L, KStopErr);
        return lua_error(L);
    }

    MainThreadCall call(fn);
    auto m = new MainThreadEvent(&call);
    mCallEvent = m;

    mMutex.unlock();
    QCoreApplication::postEvent(this, m);
    int ret = call.wait();
    mMutex.lock();
    Q_ASSERT(mCallEvent == m);
    mCallEvent = nullptr;
    mMutex.unlock();
    if (ret == KStopErr) {
        // qDebug("-call interrupted!");
        lua_pushinteger(L, KStopErr);
        return lua_error(L);
    } else {
        // qDebug("-call");
        return ret;
    }
}

bool OplRuntime::event(QEvent* ev)
{
    if (ev->type() == QEvent::User) {
        auto m = static_cast<MainThreadEvent*>(ev);
        mMutex.lock();
        if (m->call) {
            // It's not been interrupted
            mMutex.unlock();
            m->call->callAndSignal();
        } else {
            mMutex.unlock();
        }
        // QCoreApplication takes care of deleting m
        return true;
    } else {
        return QObject::event(ev);
    }
}

OplRuntime* OplRuntime::getSelf(lua_State *L)
{
    return reinterpret_cast<OplRuntime*>(lua_touserdata(L, lua_upvalueindex(1)));
}

QString OplRuntime::tolocalstring(lua_State *L, int index)
{
    auto str = lua_tostring(L, index);
    return mStringCodec->toUnicode(str);
}

QString OplRuntime::tolocalstring(lua_State *L, int index, const char* name)
{
    rawgetfield(L, index, name);
    auto result = tolocalstring(L, -1);
    lua_pop(L, 1);
    return result;
}

OplScreen::SpriteFrame OplRuntime::getSpriteFrame(lua_State* L)
{
    OplScreen::SpriteFrame frame = {
        .offset = to_point(L, -1, "offset"),
        .bitmap = to_int(L, -1, "bitmap"),
        .mask = to_int(L, -1, "mask"),
        .invertMask = to_bool(L, -1, "invertMask"),
        .blackSetMask = to_int(L, -1, "blackSetMask"),
        .blackClearMask = to_int(L, -1, "blackClearMask"),
        .blackInvertMask = to_int(L, -1, "blackInvertMask"),
        .greySetMask = to_int(L, -1, "greySetMask"),
        .greyClearMask = to_int(L, -1, "greyClearMask"),
        .greyInvertMask = to_int(L, -1, "greyInvertMask"),
        .time = (int)(to_double(L, -1, "time") * 1000000), // in microseconds
    };
    return frame;
}

int OplRuntime::graphicsop(lua_State* L)
{
    auto cmd = QString(lua_tostring(L, 1));
    if (cmd == "close") {
        mScreen->closeDrawable(lua_tointeger(L, 2));
        return 0;
    } else if (cmd == "show") {
        lua_pushinteger(L, mScreen->showWindow(lua_tointeger(L, 2), lua_toboolean(L, 3)));
        return 1;
    } else if (cmd == "setwin") {
        int drawableId = lua_tointeger(L, 2);
        QPoint pos(lua_tointeger(L, 3), lua_tointeger(L, 4));
        QSize size;
        QSize* sizePtr = nullptr;
        if (!lua_isnil(L, 5)) {
            size = QSize(lua_tointeger(L, 5), lua_tointeger(L, 6));
            sizePtr = &size;
        }
        lua_pushinteger(L, mScreen->setWindowRect(drawableId, pos, sizePtr));
        return 1;
    } else if (cmd == "order") {
        int drawableId = lua_tointeger(L, 2);
        int pos = qMax((int)lua_tointeger(L, 3), 1);
        if (mInfoWinId) {
            // Make sure nothing can sneak in front of the info win (which will always be rank=1)
            if (drawableId == mInfoWinId) {
                return 0;
            }
            pos++;
        }
        mScreen->setOrder(drawableId, pos);
        return 0;
    } else if (cmd == "rank") {
        int drawableId = lua_tointeger(L, 2);
        int result = mScreen->getRank(drawableId);
        if (mInfoWinId) {
            // The info win is a window from mScreen's point of view, but shouldn't appear in the rankings
            result--;
        }
        lua_pushinteger(L, result);
        return 1;
    } else if (cmd == "loadfont") {
        int drawableId = lua_tointeger(L, 2);
        uint32_t uid = (uint32_t)lua_tointeger(L, 3);
        OplScreen::FontMetrics metrics{};
        QString pngPath = getFont(uid, metrics);
        if (pngPath.isEmpty()) {
            lua_pushnil(L);
            lua_pushinteger(L, KErrInvalidArgs);
            return 2;
        }

        mScreen->loadPng(drawableId, pngPath);
        lua_newtable(L);
        setValue(L, "name", metrics.name);
        SET_INT(L, "height", metrics.height);
        SET_INT(L, "height", metrics.height);
        SET_INT(L, "ascent", metrics.ascent);
        SET_INT(L, "descent", metrics.descent);
        SET_INT(L, "maxwidth", metrics.maxwidth);
        lua_createtable(L, 256, 0);
        for (int i = 0; i < 256; i++) {
            lua_pushinteger(L, metrics.widths[i]);
            lua_rawseti(L, -2, i + 1);
        }
        lua_setfield(L, -2, "widths");
        return 1;
    } else if (cmd == "giprint") {
        int drawableId = lua_tointeger(L, 2);
        if (drawableId == 0) {
            if (mInfoWinId) {
                mScreen->showWindow(mInfoWinId, false);
            }
            mInfoWinHideTimer.reset();
            return 0;
        }

        mInfoWinId = drawableId;
        mScreen->showWindow(mInfoWinId, true);
        mInfoWinHideTimer.reset(new QTimer());
        connect(mInfoWinHideTimer.get(), &QTimer::timeout, this, [this]() {
            mInfoWinHideTimer.reset();
            mScreen->showWindow(mInfoWinId, false);
        });
        mInfoWinHideTimer->setSingleShot(true);
        mInfoWinHideTimer->setTimerType(Qt::PreciseTimer);
        mInfoWinHideTimer->start(2000);
        return 0;
    } else if (cmd == "busy") {
        int drawableId = lua_tointeger(L, 2);
        int delay = lua_tointeger(L, 3);
        if (drawableId == 0) {
            if (mBusyWinId) {
                mScreen->showWindow(mBusyWinId, false);
            }
            mBusyWinShowTimer.reset();
            return 0;
        }

        mBusyWinId = drawableId;
        mBusyWinShowTimer.reset(new QTimer(this));
        connect(mBusyWinShowTimer.get(), &QTimer::timeout, this, [this]() {
            mBusyWinShowTimer.reset();
            mScreen->showWindow(mBusyWinId, true);
        });
        mBusyWinShowTimer->setSingleShot(true);
        mBusyWinShowTimer->setTimerType(Qt::PreciseTimer);
        mBusyWinShowTimer->start(delay * 500); // delay is in half-seconds, so convert to milliseconds
        return 0;
    } else if (cmd == "cursor") {
        mCursorTimer.reset();
        if (mCursorDrawn) {
            // Then clear the old cursor
            drawCursor();
        }
        mCursorDrawCmd = std::nullopt;
        if (lua_type(L, 2) == LUA_TTABLE) {
            int flags = to_int(L, 2, "flags");
            constexpr int KCursorTypeObloid = 1;
            constexpr int KCursorTypeNotFlashing = 2;
            constexpr int KCursorTypeGrey = 4;
            bool round = isSibo() && (flags & KCursorTypeObloid);
            // The grey cursor color doesn't really work with the invert drawing mode, never mind.
            rawgetfield(L, 2, "rect");
            mCursorDrawCmd = {
                .type = round ? OplScreen::cmdInvert : OplScreen::fill,
                .drawableId = to_int(L, 2, "id"),
                .mode = round ? OplScreen::set : OplScreen::invert,
                .origin = QPoint(to_int(L, 3, "x"), to_int(L, 3, "y")),
                .color = (flags & KCursorTypeGrey) ? 0xFF888888 : 0xFF000000,
                .bgcolor = 0xFFFFFFFF, // doesn't really matter
                .penWidth = 1,
                .greyMode = OplScreen::drawBlack,
                .fill = {
                    .size = QSize(to_int(L, 3, "w"), to_int(L, 3, "h")),
                },
            };
            drawCursor();
            if ((flags & KCursorTypeNotFlashing) == 0) {
                mCursorTimer.reset(new QTimer());
                connect(mCursorTimer.get(), &QTimer::timeout, this, &OplRuntime::drawCursor);
                mCursorTimer->setTimerType(Qt::PreciseTimer);
                mCursorTimer->start(500);
            }
        }
        return 0;
    } else if (cmd == "clock") {
        int drawableId = lua_tointeger(L, 2);
        if (lua_type(L, 3) == LUA_TTABLE) {
            rawgetfield(L, 3, "position");
            int mode = to_int(L, 3, "mode");
            int offset = to_int(L, 3, "offset");
            if ((mode & 0x100) == 0) {
                offset = offset * 60; // 0x100 means offset in seconds rather than minutes
            }
            OplScreen::ClockInfo info = {
                .mode = mode,
                .type = oplModeToClockType(mode & 0xF, mDeviceType, mConfig["clockFormat"] == "1"),
                .offset = offset,
                .pos = QPoint(to_int(L, 4, "x"), to_int(L, 4, "y")),
                .showSeconds = (mode & 0x20) != 0,
                .showDate = (mode & 0x10) != 0,
                .format = tolocalstring(L, 3, "format"),
                .font = to_intt<uint32_t>(L, 3, "font"),
                .style = to_intt<uint32_t>(L, 3, "style"),
            };
            if (info.type == customFormatS3a || info.type == customFormatS5) {
                info.showSeconds = oplClockFormatHasSeconds(info.format.toUtf8().data());
            }
            mScreen->clock(drawableId, &info);
        } else {
            mScreen->clock(drawableId, nullptr);
        }
        return 0;
    } else if (cmd == "sprite") {
        int windowId = lua_tointeger(L, 2);
        int spriteId = lua_tointeger(L, 3);
        if (lua_isnil(L, 4)) {
            mScreen->sprite(windowId, spriteId, nullptr);
            return 0;
        }
        OplScreen::Sprite sprite{};
        sprite.origin = to_point(L, 4, "origin");
        sprite.global = to_bool(L, 4, "global");
        rawgetfield(L, 4, "frames");
        for (int i = 1; ; i++) {
            if (lua_rawgeti(L, -1, i) != LUA_TTABLE) {
                lua_pop(L, 1);
                break;
            }
            sprite.frames.append(getSpriteFrame(L));
            lua_pop(L, 1); // frame
        }
        lua_pop(L, 1); // frames
        mScreen->sprite(windowId, spriteId, &sprite);
        return 0;
    } else if (cmd == "peekline") {
        int drawableId = lua_tointeger(L, 2);
        QPoint point(lua_tointeger(L, 3), lua_tointeger(L, 4));
        int numPixels = lua_tointeger(L, 5);
        auto mode = (OplScreen::PeekMode)lua_tointeger(L, 6);
        pushValue(L, mScreen->peekLine(drawableId, point, numPixels, mode));
        return 1;
    } else if (cmd == "getimg") {
        int drawableId = lua_tointeger(L, 2);
        QRect rect(to_int(L, 3, "x"), to_int(L, 3, "y"), to_int(L, 3, "w"), to_int(L, 3, "h"));
        pushValue(L, mScreen->getImageData(drawableId, rect));
        return 1;
    } else {
        qWarning("Unhandled graphicsop %s", qPrintable(cmd));
        return 0;
    }
}

// This is intended to be layout-compatible with QRgb, ie it sets the top byte to opaque alpha 0xFF
static uint32_t to_rgb(lua_State* L, int idx, const char* name)
{
    rawgetfield(L, idx, name);
    uint32_t result = 0xFF000000 | (to_int(L, -1, "r") << 16) | (to_int(L, -1, "g") << 8) | to_int(L, -1, "b");
    lua_pop(L, 1);
    return result;
}

int OplRuntime::draw(lua_State* L)
{
    // qDebug("draw top=%d", lua_gettop(L));
    return call([this, L/*, &pixelsWritten*/] {
        return drawMainThread(L);
    });
}

int OplRuntime::drawMainThread(lua_State* L)
{
    int pixelsWritten = 0;
    mScreen->beginBatchDraw();
    for (int i = 0; ; i++) {
        // qDebug("draw[mainthread] i=%d top=%d", i, lua_gettop(L));
        int t = lua_rawgeti(L, 1, i + 1);
        // qDebug("draw %d t=%d", i, t);
        if (t != LUA_TTABLE) {
            break;
        }
        OplScreen::DrawCmd cmd = {
            .type = OplScreen::fill, // Just to shut up compiler warning
            .drawableId = to_int(L, 2, "id"),
            .mode = (OplScreen::DrawCmdMode)to_int(L, 2, "mode"),
            .origin = QPoint(to_int(L, 2, "x"), to_int(L, 2, "y")),
            .color = to_rgb(L, 2, "color"),
            .bgcolor = to_rgb(L, 2, "bgcolor"),
            .penWidth = to_int(L, 2, "penwidth"),
            .greyMode = (OplScreen::GreyMode)to_int(L, 2, "greyMode"),
            .shutUpCompiler = 0,
        };
        if (cmd.penWidth == 0) cmd.penWidth = 1;
        QString type = to_string(L, 2, "type");
        if (type == "fill") {
            cmd.type = OplScreen::fill;
            cmd.fill.size = QSize(to_int(L, 2, "width"), to_int(L, 2, "height"));
            pixelsWritten += cmd.fill.size.width() * cmd.fill.size.height();
        } else if (type == "line") {
            cmd.type = OplScreen::line;
            QPoint p(to_int(L, 2, "x2"), to_int(L, 2, "y2"));

            // Line drawing has some pretty weird semantics. Where QPainter draws every pixel of the requested line,
            // Series 5 never draws the end pixel, and Series 3 never draws the lowest x/y coordinate pixel. Which
            // is really hard to figure how to correct for in the case of oblique lines when you're not doing the line
            // scanning yourself. The Lua code normalises the series 3 vs 5 difference, so we just need to avoid
            // drawing the last pixel, as accurately as possible - we will only handle the vertical/horizonal cases.
            if (p.x() == cmd.origin.x() && p.y() > cmd.origin.y()) {
                p.ry() -= 1;
            } else if (p.y() == cmd.origin.y() && p.x() > cmd.origin.x()) {
                p.rx() -= 1;
            }
            cmd.line.endPoint = p;
            // Manhattan approximation
            pixelsWritten += qAbs(cmd.origin.x() - cmd.line.endPoint.x()) + qAbs(cmd.origin.y() - cmd.line.endPoint.y());
        } else if (type == "circle") {
            cmd.type = OplScreen::circle;
            cmd.circle.radius = to_int(L, 2, "r");
            cmd.circle.fill = to_bool(L, 2, "fill");
            if (cmd.circle.fill) {
                pixelsWritten += 3 * cmd.circle.radius * cmd.circle.radius; // Close enough to pi * r^2
            } else {
                pixelsWritten += 6 * cmd.circle.radius; // Close enough to 2 * pi * r
            }
        } else if (type == "ellipse") {
            cmd.type = OplScreen::ellipse;
            cmd.ellipse.hRadius = to_int(L, 2, "hradius");
            cmd.ellipse.vRadius = to_int(L, 2, "vradius");
            cmd.ellipse.fill = to_bool(L, 2, "fill");
            if (cmd.circle.fill) {
                pixelsWritten += 3 * cmd.ellipse.hRadius * cmd.ellipse.vRadius; // Close enough
            } else {
                pixelsWritten += 3 * (cmd.ellipse.hRadius + cmd.ellipse.vRadius); // Close enough
            }
        } else if (type == "box") {
            cmd.type = OplScreen::box;
            cmd.box.size = QSize(to_int(L, 2, "width"), to_int(L, 2, "height"));
            pixelsWritten += 2 * cmd.box.size.width() + 2 * cmd.box.size.height();
        } else if (type == "mcopy") {
            OplScreen::CopyMultipleCmd cpycmd = {
                .srcId = to_int(L, 2, "srcid"),
                .destId = cmd.drawableId,
                .color = cmd.bgcolor,
                .invert = cmd.mode == OplScreen::invert,
                .greyMode = cmd.greyMode,
            };
            QVector<QRect> rects;
            QVector<QPoint> points;
            int numPixels = 0;
            for (int i = 1; ; i += 6) {
                lua_rawgeti(L, 2, i);
                lua_rawgeti(L, 2, i+1);
                lua_rawgeti(L, 2, i+2);
                lua_rawgeti(L, 2, i+3);
                lua_rawgeti(L, 2, i+4);
                if (lua_rawgeti(L, 2, i+5) != LUA_TNUMBER) {
                    lua_pop(L, 6);
                    break;
                }
                QRect r(lua_tointeger(L, -6), lua_tointeger(L, -5), lua_tointeger(L, -4), lua_tointeger(L, -3));
                numPixels += r.width() * r.height();
                rects.append(r);
                points.append(QPoint(lua_tointeger(L, -2), lua_tointeger(L, -1)));
                lua_pop(L, 6);
            }
            pixelsWritten += numPixels;
            mScreen->copyMultiple(cpycmd, rects, points);
            lua_pop(L, 1); // cmd
            continue;
        } else if (type == "bitblt") {
            rawgetfield(L, 2, "bitmap");
            int width = to_int(L, -1, "width");
            int height = to_int(L, -1, "height");
            bool color = to_bool(L, -1, "isColor");
            auto data = to_bytearray(L, -1, "normalizedImgData");
            lua_pop(L, 1); // bitmap

            mScreen->bitBlt(cmd.drawableId, color, width, height, data);
            pixelsWritten += width * height;
            lua_pop(L, 1); // cmd
            continue;
        } else if (type == "scroll") {
            cmd.type = OplScreen::scroll;
            cmd.scroll.dx = to_int(L, 2, "dx");
            cmd.scroll.dy = to_int(L, 2, "dy");
            rawgetfield(L, 2, "rect");
            cmd.scroll.rect = QRect(to_int(L, -1, "x"), to_int(L, -1, "y"), to_int(L, -1, "w"), to_int(L, -1, "h"));
            pixelsWritten += cmd.scroll.rect.width() * cmd.scroll.rect.height(); // Close enough?
            lua_pop(L, 1);
        } else if (type == "border") {
            cmd.type = OplScreen::border;
            cmd.border.borderType = to_int(L, 2, "btype");
            cmd.border.rect = QRect(cmd.origin.x(), cmd.origin.y(), to_int(L, 2, "width"), to_int(L, 2, "height"));
            cmd.border.epoc32 = !isSibo();
            pixelsWritten += cmd.border.rect.width() * 2 + cmd.border.rect.height() * 2; // Close enough
        } else if (type == "copy") {
            cmd.type = OplScreen::copy;
            cmd.copy.srcDrawableId = to_int(L, 2, "srcid");
            cmd.copy.maskDrawableId = to_int(L, 2, "mask");
            cmd.copy.srcRect = QRect(to_int(L, 2, "srcx"), to_int(L, 2, "srcy"), to_int(L, 2, "width"), to_int(L, 2, "height"));
            pixelsWritten += cmd.copy.srcRect.width() * cmd.copy.srcRect.height(); // Doesn't account for clipping, close enough
        } else if (type == "patt") {
            cmd.type = OplScreen::pattern;
            cmd.pattern.srcDrawableId = to_int(L, 2, "srcid");
            cmd.pattern.size = QSize(to_int(L, 2, "width"), to_int(L, 2, "height"));
            pixelsWritten += cmd.pattern.size.width() * cmd.pattern.size.height();
        } else if (type == "invert") {
            cmd.type = OplScreen::cmdInvert;
            cmd.invert.size = QSize(to_int(L, 2, "width"), to_int(L, 2, "height"));
            pixelsWritten += cmd.invert.size.width() * cmd.invert.size.height();
        } else {
            qWarning("Unhandled draw cmd %s", qPrintable(type));
            lua_pop(L, 1); // cmd
            continue;
        }
        mScreen->draw(cmd);
        lua_pop(L, 1); // cmd
    }
    mScreen->endBatchDraw();
    didWritePixels(pixelsWritten);
    return 0;
}

int OplRuntime::createWindow(lua_State* L)
{
    int drawableId = lua_tointeger(L, 1);
    QRect rect(lua_tointeger(L, 2), lua_tointeger(L, 3), lua_tointeger(L, 4), lua_tointeger(L, 5));
    int flags = lua_tointeger(L, 6);
    OplScreen::BitmapMode mode = (OplScreen::BitmapMode)(flags & 0xFF);
    if (mode == OplScreen::gray4 && isSibo()) {
        // On SIBO flags was actually a boolean for use grey plane, so mode=1 actually means monochromeWithGreyPlane
        mode = OplScreen::monochromeWithGreyPlane;
    }
    int shadow = 0;
    if ((flags & 0xF0) != 0) {
        shadow = 2 * ((flags & 0xF00) >> 8);
    }
    lua_pushinteger(L, mScreen->createWindow(drawableId, rect, mode, shadow));
    if (mInfoWinId) {
        // Keep info win on top
        mScreen->setOrder(mInfoWinId, 1);
    }

    return 1;
}

int OplRuntime::createBitmap(lua_State* L)
{
    int drawableId = lua_tointeger(L, 1);
    QSize size(lua_tointeger(L, 2), lua_tointeger(L, 3));
    // Nothing except OPL likes zero-sized windows/bitmaps...
    if (size.width() == 0) {
        size.setWidth(1);
    }
    if (size.height() == 0) {
        size.setHeight(1);
    }
    OplScreen::BitmapMode mode = (OplScreen::BitmapMode)lua_tointeger(L, 4);
    lua_pushinteger(L, mScreen->createBitmap(drawableId, size, mode));
    return 1;
}

void OplRuntime::pressMenuKey()
{
    keyEvent(QKeyEvent(QEvent::KeyPress, Qt::Key_F1, Qt::NoModifier));
    keyEvent(QKeyEvent(QEvent::KeyRelease, Qt::Key_F1, Qt::NoModifier));
}

void OplRuntime::pressDiamondKey()
{
    Q_ASSERT(isSiboDeviceType(mDeviceType));
    keyEvent(QKeyEvent(QEvent::KeyPress, Qt::Key_F2, Qt::NoModifier));
    keyEvent(QKeyEvent(QEvent::KeyRelease, Qt::Key_F2, Qt::NoModifier));
}

void OplRuntime::pressHelpKey()
{
    Q_ASSERT(isSiboDeviceType(mDeviceType));
    keyEvent(QKeyEvent(QEvent::KeyPress, Qt::Key_F3, Qt::NoModifier));
    keyEvent(QKeyEvent(QEvent::KeyRelease, Qt::Key_F3, Qt::NoModifier));
}

void OplRuntime::keyEvent(const QKeyEvent& event)
{
    // qDebug("keyEvent %d type=%d repeat=%d", event.key(), event.type(), event.isAutoRepeat());

    if (event.type() == QEvent::KeyRelease && event.isAutoRepeat()) {
        // Linux and Windows send:
        // Key press autorepeat=0
        // Key release autorepeat=1
        // Key press autorepeat=1
        // Key release autorepeat=1
        // ...
        // Key release autorepeat=0
        //
        // Whereas mac does what seems far more sensible and sends
        // Key press autorepeat=0
        // Key press autorepeat=1
        // Key press autorepeat=1
        // Key press autorepeat=1
        // ...
        // Key release autorepeat=0
        //
        // No idea why this isn't abstracted by Qt or why the platforms behave differently. We want something closer to
        // the mac model, so ignore any key releases where autorepeat is set.
        return;
    }
    int32_t oplcode = 0;
    opl::Modifiers modifiers = getOplModifiers(event.modifiers());
    if (!isSibo()) {
        // Series 5 doesn't have psion key, make sure we don't expose it
        modifiers.setFlag(opl::psionModifier, false);
    }
    if (event.text().size() == 1) {
        auto ch = event.text()[0].unicode();
        oplcode = oplUnicodeToKeycode(ch);
        // TODO We could do with some better handling for capslock here
    }
    if (!oplcode) {
        oplcode = qtKeyToOpl(event.key());
    }
    if (!oplcode) return;

    int32_t scan = oplScancodeForKeycode(oplcode, isSibo());
    // -1 means invalid, because in SIBO 0 is a valid scan code (for enter)
    if (scan < 0) {
        // Possible if eg the user presses a sibo-specific key on a non-sibo device
        qWarning("unhandled keycode %d", oplcode);
        return;
    }
    int32_t timestamp = (int32_t)((uint32_t)event.timestamp() * 1000);

    if (event.type() == QEvent::KeyPress) {
        // SIBO didn't have keyup/down events
        if (!event.isAutoRepeat() && !isSibo()) {
            // Calling addEvent({ ... }) as one statement crashes some GCC versions :(
            Event e = {
                .code = opl::keydown,
                .keyupdown = {
                    .timestamp = timestamp,
                    .scancode = scan,
                    .modifiers = modifiers,
                }
            };
            addEvent(e);
        }
        auto keypressCode = oplModifiedKeycode(oplcode, modifiers);
        if (keypressCode) {
            Event e = {
                .code = keypressCode,
                .keypress = {
                    .timestamp = timestamp,
                    .scancode = scan,
                    .modifiers = modifiers,
                    .repeat = event.isAutoRepeat() ? 1 : 0
                }
            };
            addEvent(e);
        }
    } else if (event.type() == QEvent::KeyRelease && !isSibo()) {
        Event e = {
            .code = opl::keyup,
            .keyupdown = {
                .timestamp = timestamp,
                .scancode = scan,
                .modifiers = modifiers,
            }
        };
        addEvent(e);
    }
}

void OplRuntime::mouseEvent(const QMouseEvent& event, int windowId)
{
    if (isSibo()) {
        return;
    }

#if QT_VERSION >= QT_VERSION_CHECK(6, 0, 0)
    QPoint screenPos = event.globalPosition().toPoint();
#else
    QPoint screenPos = event.globalPos();
#endif

    int32_t timestamp = (int32_t)((uint32_t)event.timestamp() * 1000);
    opl::Modifiers modifiers = getOplModifiers(event.modifiers());
    auto type = event.type();
    if (type == QEvent::MouseButtonPress || type == QEvent::MouseButtonDblClick) {
        Event penDownEvent = {
            .code = opl::pendown,
            .pencontact = {
                .timestamp = timestamp,
                .windowId = windowId,
            },
        };

        uint32_t penModifiers = oplModifiersToTEventModifiers(modifiers);
        if (type == QEvent::MouseButtonDblClick) {
            penModifiers |= opl::teventDoubleClick;
        }
        Event e = {
            .code = opl::pen,
            .penevent = {
                .timestamp = timestamp,
                .windowId = windowId,
                .pointerType = opl::pointerDown,
                .modifiers = penModifiers,
                .x = event.pos().x(),
                .y = event.pos().y(),
                .xscreen = screenPos.x(),
                .yscreen = screenPos.y(),
            },
        };
        addEvent(penDownEvent);
        addEvent(e);
    } else if (type == QEvent::MouseButtonRelease) {
        Event e = {
            .code = opl::pen,
            .penevent = {
                .timestamp = timestamp,
                .windowId = windowId,
                .pointerType = opl::pointerUp,
                .modifiers = oplModifiersToTEventModifiers(modifiers),
                .x = event.pos().x(),
                .y = event.pos().y(),
                .xscreen = screenPos.x(),
                .yscreen = screenPos.y(),
            },
        };
        addEvent(e);
    } else if (type == QEvent::MouseMove) {
        Event e = {
            .code = opl::pen,
            .penevent = {
                .timestamp = timestamp,
                .windowId = windowId,
                .pointerType = opl::pointerDrag,
                .modifiers = oplModifiersToTEventModifiers(modifiers),
                .x = event.pos().x(),
                .y = event.pos().y(),
                .xscreen = screenPos.x(),
                .yscreen = screenPos.y(),
            },
        };
        addEvent(e);
    }
}

void OplRuntime::focusEvent(bool focussed)
{
    if (mIgnoreFocusEvents) {
        return;
    }
    if (focussed && !mHasBackgrounded) {
        // Apps do not get a foreground event until they've been backgrounded at least once
        return;
    }
    if (!focussed) {
        mHasBackgrounded = true;
    }

    Event e = {
        .code = focussed ? opl::foregrounded : opl::backgrounded,
        .focusevent = {
            .timestamp = 0, // No clue how to generate a compatible timestamp given we're using QInputEvent::timestamp elsewhere...
        },
    };
    addEvent(e);
}

void OplRuntime::closeEvent()
{
    Event e = {
        .code = opl::command,
        .keypress = {},
    };
    mGetCmd = "X";
    addEvent(e);
}

void OplRuntime::addEvent(const OplRuntime::Event& event)
{
    if (!mThread) {
        // If we're not running anything, don't accumulate events
        return;
    }
    mMutex.lock();
    mEvents.append(event);
    if (event.code == opl::keydown) {
        mKeysDown.insert(event.keyupdown.scancode);
    } else if (event.code == opl::keyup) {
        mKeysDown.remove(event.keyupdown.scancode);
    }
    if (checkEventRequest_locked()) {
        unlockAndSignalIfWaiting();
    } else {
        mMutex.unlock();
    }
}

void OplRuntime::callCompletion(lua_State* L, uint32_t ref, int code, const QByteArray& data, bool unref)
{
    // qDebug("Completing ref %X code %d", ref, code);
    lua_getfield(L, LUA_REGISTRYINDEX, "requests");
    lua_rawgeti(L, -1, ref); // completion fn
    if (lua_isnil(L, -1)) {
        qDebug("Attempting to complete ref %X code %d which is not found in requests!", ref, code);
        lua_pop(L, 2); // requests, nil completion fn
        return;
    }
    lua_pushinteger(L, code);
    if (data.isEmpty()) {
        lua_pushnil(L);
    } else {
        pushValue(L, data);
    }
    lua_call(L, 2, 0); // completion(code, data)
    // Top of stack is now requests
    if (unref) {
        lua_pushnil(L);
        lua_rawseti(L, -2, ref);
    }
    lua_pop(L, 1); // requests
}

// asyncRequest("event", addr, completion, consume, keyfilter)
// asyncRequest("after", addr, completion, period)
// asyncRequest("at", addr, completion, time)
// asyncRequest("playsound", addr, completion, data, [channel])
int OplRuntime::asyncRequest(lua_State* L)
{
    QString requestName(lua_tostring(L, 1));
    uint32_t statAddr = (uint32_t)lua_tointeger(L, 2);
    Q_ASSERT(statAddr != 0);

    lua_getfield(L, LUA_REGISTRYINDEX, "requests");
    lua_pushinteger(L, statAddr);
    lua_pushvalue(L, 3); // completion
    // qDebug("asyncRequest %s %X=%s", qPrintable(requestName), statAddr, lua_typename(L, lua_type(L, -1)));
    lua_rawset(L, -3); // registry.requests[statAddr] = completion
    lua_pop(L, 1); // requests

    // type-specific parameters start at index 4

    if (requestName == "event") {
        bool consume = lua_toboolean(L, 4);
        bool keyfilter = lua_toboolean(L, 5);
        QMutexLocker lock(&mMutex);

        if (mEventRequest) {
            // Duplicate event requests set the former's stat to KErrIOCancelled but does _not_ signal them
            // qDebug("Cancelling previous event request");
            bool shouldUnref = mEventRequest->ref() != statAddr;
            callCompletion(L, mEventRequest->ref(), KErrIOCancelled, QByteArray(), shouldUnref);
            mPendingRequests.remove(mEventRequest->ref());
            delete mEventRequest;
            mEventRequest = nullptr;
        }

        // Similarly, in case there's another event request that supersedes one that's already finished but
        // which hasn't yet been completed, redirect that completion to now refer to this statAddr instead. Yes this
        // is nasty but it is what the OPL semantics seem to require to avoid dropping events. This possibly may not
        // do the same as real hardware in the case of a mix of KEYA and GETEVENTA32 calls but I've not seen any app be
        // _quite_ that crazy.
        for (int i = mPendingCompletions.count() - 1; i >= 0; i--) {
            if (mPendingCompletions[i].type == AsyncHandle::event) {
                mPendingCompletions[i].ref = statAddr;
                return 0;
            }
        }

        mEventRequest = new EventRequest(statAddr, consume, keyfilter);
        callCompletion(L, statAddr, KErrFilePending);
        mPendingRequests.insert(statAddr, mEventRequest);
        checkEventRequest_locked();
    } else if (requestName == "after") {
        return call([this, L, statAddr]() {
            int interval = lua_tointeger(L, 4);
            // qDebug("asyncRequest after %d", interval);
            auto ev = new AsyncHandle(this, statAddr, AsyncHandle::after);
            mMutex.lock();
            mPendingRequests.insert(statAddr, ev);
            mMutex.unlock();
            QTimer::singleShot(interval, Qt::PreciseTimer, ev, [this, ev] {
                asyncFinished(ev, KErrNone);
            });
            return 0;
        });
    } else if (requestName == "at") {
        return call([this, L, statAddr]() {
            auto time = lua_tointeger(L, 4);
            auto ev = new AsyncHandle(this, statAddr, AsyncHandle::at);
            mMutex.lock();
            mPendingRequests.insert(statAddr, ev);
            mMutex.unlock();
            auto t = QDateTime::fromSecsSinceEpoch(time);
            QTimer::singleShot(QDateTime::currentDateTime().msecsTo(t), Qt::PreciseTimer, ev, [this, ev] {
                asyncFinished(ev, KErrNone);
            });
            return 0;
        });
    } else if (requestName == "playsound") {
        return call([this, L, statAddr]() {
            auto data = to_bytearray(L, 4);
            int channel = lua_tointeger(L, 5);
            if (!channel) channel = 1;
            auto ev = new AsyncHandle(this, statAddr, AsyncHandle::playsound);
            mMutex.lock();
            mPendingRequests.insert(statAddr, ev);
            mMutex.unlock();
            mScreen->playSound(ev, channel-1, data);
            return 0;
        });
    } else {
        return luaL_error(L, "TODO asyncRequest %s", lua_tostring(L, 1));
    }
    return 0;
}

int OplRuntime::cancelRequest(lua_State* L)
{
    return call([this, L]() {
        uint32_t statAddr = lua_tointeger(L, 1);
        Q_ASSERT(statAddr != 0);
        mMutex.lock();
        AsyncHandle* h = mPendingRequests.value(statAddr, nullptr);
        // qDebug("Cancelling request statAddr=%x h=%p", statAddr, h);
        if (h) {
            asyncFinished_locked(h, KErrIOCancelled);
            if (h == mEventRequest) {
                mEventRequest = nullptr;
            }
        }
        mMutex.unlock();
        delete h;
        return 0;
    });
}

void OplRuntime::unlockAndSignalIfWaiting()
{
    if (mPaused) {
        // When paused, an asynchronous event completing should not signal the Lua thread
        mMutex.unlock();
        return;
    }

    bool waitingForEvent = mWaiting;
    // clearing mWaiting indicates that a subsequent addEvent etc shouldn't re-signal mWaitSemaphore (until/unless it waits again)
    mWaiting = false;
    mMutex.unlock();
    if (mDebugging && mDebugInfo.paused && !mInterrupted) {
        updateDebugInfo(L);
    }
    if (waitingForEvent) {
        mWaitSemaphore.release();
    }
}

// Public fn, call from main thread (signals Lua thread). We make sure not to delete asyncHandle while locked, because
// that could have side-effects due to QObject parenting leading to deadlocks (Qt 5's QAudioOutput, looking at you).
void OplRuntime::asyncFinished(AsyncHandle* asyncHandle, int code)
{
    ASSERT_MAIN_THREAD();
    mMutex.lock();
    asyncFinished_locked(asyncHandle, code);
    unlockAndSignalIfWaiting();
    delete asyncHandle;
}

void OplRuntime::eventRequestComplete_locked(const Event* event)
{
    QByteArray data;
    if (event) {
        data = QByteArray(reinterpret_cast<const char*>(event), sizeof(Event));
    }
    asyncFinished_locked(mEventRequest, KErrNone, data);
}

// Private fn, callable from any thread depending on the type of async event. Does not signal. Removes asyncHandle from
// mPendingRequests but does not delete it.
void OplRuntime::asyncFinished_locked(AsyncHandle* asyncHandle, int code, const QByteArray& data)
{
    auto ref = asyncHandle->ref();
    AsyncHandle* h = mPendingRequests.take(ref);
    // qDebug("asyncFinished asyncHandle=%p ref=0x%X h=%p code=%d", asyncHandle, ref, h, code);
    Q_ASSERT(h);
    Q_ASSERT(h == asyncHandle);
    Completion completion = {
        .type = h->type(),
        .ref = h->ref(),
        .code = code,
        .data = data
    };
    mPendingCompletions.append(completion);
}

// Must be locked on entry, unlocks when returning true
bool OplRuntime::completeAnyRequest_locked(lua_State *L)
{
    CHECK_STACK_BALANCED(L);

    if (mPendingCompletions.count()) {
        Completion c = mPendingCompletions.takeFirst();
        mMutex.unlock();
        // qDebug("Completing request for ref %X code %d", c.ref, c.code);
        callCompletion(L, c.ref, c.code, c.data, true);
        return true;
    }
    return false;
}

bool OplRuntime::checkEventRequest_locked()
{
    if (!mEventRequest) {
        return false;
    }

    bool foundEvent = false;

    if (mEventRequest->keyfilter) {
        while (mEvents.count() && !foundEvent) {
            if (mEvents[0].isKeyEvent()) {
                foundEvent = true;
            } else {
                // Drop event and keep looking
                mEvents.removeFirst();
            }
        }
    } else {
        foundEvent = !mEvents.isEmpty();
    }

    if (foundEvent) {
        if (mEventRequest->consume) {
            eventRequestComplete_locked(&mEvents[0]);
            mEvents.removeFirst();
        } else {
            eventRequestComplete_locked(nullptr);
        }
        delete mEventRequest;
        mEventRequest = nullptr;
    }

    return foundEvent;
}

int OplRuntime::waitForAnyRequest(lua_State* L)
{
    // qDebug("+waitForAnyRequest");
    while (true) {
        mMutex.lock();
        if (mInterrupted) {
            mMutex.unlock();
            lua_pushinteger(L, KStopErr);
            return lua_error(L);
        }
        mWaiting = false;
        if (completeAnyRequest_locked(L)) {
            lua_pushboolean(L, true);
            // qDebug("-waitForAnyRequest completed");
            return 1;
        } else {
            // still locked
            mWaiting = true;
            bool shouldPause = mPaused;
            mMutex.unlock();
            // Wait for something else to happen
            // qDebug("waitForAnyRequest waiting for signal...");
            if (shouldPause) {
                call([this, L] {
                    updateDebugInfo(L);
                    return 0;
                });
            }
            mWaitSemaphore.acquire();
            // qDebug("waitForAnyRequest got signal from mainthread");
        }
    }
}

int OplRuntime::testEvent(lua_State *L)
{
    mMutex.lock();
    bool gotEvents = !mEvents.isEmpty();
    mMutex.unlock();
    lua_pushboolean(L, gotEvents);
    return 1;
}

int OplRuntime::checkCompletions(lua_State *L)
{
    int result = 0;
    mMutex.lock();
    while (true) {
        bool found = completeAnyRequest_locked(L);
        if (found) {
            result++;
            mMutex.lock();
            // And go round again
        } else {
            break;
        }
    }
    mMutex.unlock();
    lua_pushinteger(L, result);
    return 1;
}

int OplRuntime::getTime(lua_State *L)
{
    qint64 now = QDateTime::currentMSecsSinceEpoch();
    lua_pushnumber(L, (double)now / 1000.0);
    return 1;
}

int OplRuntime::utctime(lua_State *L)
{
    // Really annoying Lua can't/won't use timegm...
    tm ts {};
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_settop(L, 1); /* make sure table is at the top */
    ts.tm_sec = to_int(L, -1, "sec");
    ts.tm_min = to_int(L, -1, "min");
    ts.tm_hour = to_int(L, -1, "hour");
    int day = to_int(L, -1, "day");
    int mon = to_int(L, -1, "month");
    int year = to_int(L, -1, "year");
    if (!day || !mon || !year) {
        lua_pushnil(L);
        lua_pushstring(L, "missing field!");
        return 2;
    }
    ts.tm_mday = day;
    ts.tm_mon = mon - 1;
    ts.tm_year = year - 1900;
    time_t t = timegm(&ts);
    if (t == -1) {
        lua_pushnil(L);
        lua_pushstring(L, "time result cannot be represented");
        return 2;
    }
    lua_pushinteger(L, t);
    return 1;
}

QTextCodec* OplRuntime::codecForEra(const QString& era)
{
    bool eraIsSibo = era == "sibo";
    if (eraIsSibo) {
        return QTextCodec::codecForName("cp850");
    } else {
        return QTextCodec::codecForName("windows-1252");
    }
}

int OplRuntime::setEra(lua_State *L)
{
    QString era(lua_tostring(L, 1));
    bool eraIsSibo = era == "sibo";
    int translatorVersion = lua_tointeger(L, 2);
    mStringCodec = codecForEra(era);
    mFs->setStringCodec(*mStringCodec);

    if (eraIsSibo != isSibo() && !mIgnoreOpoEra) {
        auto deviceType = eraIsSibo ? psionSeries3c : psionSeries5;
        switch (translatorVersion) {
        case oplS3:
            deviceType = psionSeries3;
            break;
        case opl1993:
            deviceType = psionSeries3c;
            break;
        case opler1:
            deviceType = psionSeries5;
            break;
        default:
            break;
        }
        setDeviceType(deviceType);
    }
    return 0;
}

int OplRuntime::getConfig(lua_State *L)
{
    pushValue(L, mConfig.value(lua_tostring(L, 1)));
    return 1;
}

int OplRuntime::setConfig(lua_State *L)
{
    QString k = lua_tostring(L, 1);
    QString v = lua_tostring(L, 2);
    qDebug("setConfig %s %s", qPrintable(k), qPrintable(v));
    mConfig[k] = v;
    if (k == "clockFormat") {
        bool digital = v == "1";
        emit systemClockChanged(digital);
    }
    return 0;
}

void OplRuntime::setSpeed(OplRuntime::Speed speed)
{
    QMutexLocker locker(&mMutex);
    if (speed != mSpeed) {
        mSpeed = speed;
        locker.unlock();
        emit speedChanged();
    }
}

OplRuntime::Speed OplRuntime::getSpeed() const
{
    QMutexLocker locker(&mMutex);
    return (Speed)mSpeed;
}

void OplRuntime::runFaster()
{
    QMutexLocker locker(&mMutex);
    if (mSpeed != Fastest) {
        mSpeed++;
        locker.unlock();
        emit speedChanged();
    }
}

void OplRuntime::runSlower()
{
    QMutexLocker locker(&mMutex);
    if (mSpeed != Slowest) {
        mSpeed--;
        locker.unlock();
        emit speedChanged();
    }
}

const int64_t kOpTime = 3500; // in nanoseconds
const int64_t kSiboMultiplier = 10;

int OplRuntime::opsync(lua_State* L)
{
    bool shouldWait = false;
    uint32_t addr = (uint32_t)lua_tointeger(L, 2);
    // qDebug("opsync %s ip=%x", lua_tostring(L, 1), addr);
    mMutex.lock();
    if (mStepMode == SingleStepping) {
        mPaused = true;
        // qDebug("Single step pausing at ip=%x", addr);
    } else if ((mStepMode == SteppingOver || mStepMode == SteppingIn)
            && mCurrentLevel == mSteppingLevel
            && (addr < mStepLimit.first || addr >= mStepLimit.second)) {
        mPaused = true;
        // qDebug("Step in/over exceeded the instruction range, pausing at ip=%x", addr);
    }
    auto brkiter = mBreakpoints.find(addr);
    if (brkiter != mBreakpoints.end()) {
        auto mod = lua_tostring(L, 1);
        if (mod && brkiter->contains(mFs->getNativePath(QString(mod)))) {
            mPaused = true;
        }
    }

    if (mPaused) {
        mWaiting = true;
        mStepMode = NotStepping;
        shouldWait = true;
    }
    bool shouldUpdateDebugInfo = shouldWait || debugInfoStale();
    std::optional<bool> pendingSetHeapCheck = mPendingSetHeapCheck;
    mPendingSetHeapCheck = std::nullopt;
    mMutex.unlock();

    if (pendingSetHeapCheck.has_value()) {
        doSetHeapCheck(L, *pendingSetHeapCheck);
    }

    if (shouldUpdateDebugInfo) {
        call([this, L] {
            updateDebugInfo(L);
            return 0;
        });
    }

    if (shouldWait) {
        mWaitSemaphore.acquire();
    }

    auto speed = getSpeed();
    auto optime = kOpTime * (isSibo() ? kSiboMultiplier : 1);
    if (speed != Fastest) {
        auto elapsed = mLastOpTime.nsecsElapsed();
        if (elapsed < optime) {
            struct timespec t;
            t.tv_sec = 0;
            t.tv_nsec = optime - elapsed;
            nanosleep(&t, NULL);
        }
        mLastOpTime.start();
    }
    return 0;
}

int OplRuntime::debugEvent(lua_State* L)
{
    auto ev = QString(lua_tostring(L, 1));
    // qDebug("debugEvent %s", qPrintable(ev));
    QMutexLocker lock(&mMutex);
    bool shouldBreak = false;
    bool isErr = false;
    bool isLuaFrame = false;
    if (mBreakOnErr && ev == "err") {
        // An epoc error has occurred (eg a RAISE or a leave)
        shouldBreak = true;
        isErr = true;
    }
    if (ev == "error") {
        // An opolua untrappable doom condition
        shouldBreak = true;
        isErr = true;
    }
    if (ev == "framechange") {
        mCurrentLevel = (int)lua_tointeger(L, 2);
        // Don't break during step in when entering a Lua frame
        isLuaFrame = lua_toboolean(L, 3);
    }
    if (ev == "heaperr") {
        shouldBreak = true;
        isErr = true;
    }
    if (ev == "stop") {
        shouldBreak = true;
    }

    if ((mStepMode == SteppingOut || mStepMode == SteppingOver) && mCurrentLevel && mCurrentLevel < mSteppingLevel) {
        shouldBreak = true;
        mStepMode = NotStepping;
    } else if (mStepMode == SteppingIn && mCurrentLevel != mSteppingLevel && !isLuaFrame) {
        // Stepping in to a return should probably break at the unwind
        shouldBreak = true;
        mStepMode = NotStepping;
    }

    if (shouldBreak && mDebugging) {
        mPaused = true;
        mWaiting = true;
        lock.unlock();
        call([this, L, isErr] {
            updateDebugInfo(L, isErr);
            return 0;
        });
        mWaitSemaphore.acquire();
    }
    return 0;
}

constexpr int64_t kDelayPerPixel = 100; // In nanoseconds. Total guess.
void OplRuntime::didWritePixels(int numPixels)
{
    // qDebug("didWritePixels(%d)", numPixels);
    QMutexLocker lock(&mMutex);
    int64_t delay_ns = (9 - mSpeed) * numPixels * kDelayPerPixel * (isSibo() ? kSiboMultiplier : 1);
    lock.unlock();

    struct timespec t;
    t.tv_sec = 0;
    t.tv_nsec = delay_ns;
    nanosleep(&t, NULL);
}

int OplRuntime::system(lua_State *L)
{
    QString cmd(lua_tostring(L, 1));
    if (cmd == "setAppTitle") {
        auto name = tolocalstring(L, 2);
        emit titleChanged(name);
    } else if (cmd == "displayTaskList" || cmd == "runApp" || cmd == "setBackground" || cmd == "setForeground") {
        // Ignore these
    } else if (cmd == "escape") {
        setEscape(lua_toboolean(L, 2));
    } else if (cmd == "getCmd") {
        pushValue(L, mGetCmd);
        bool isCloseEvent = mGetCmd == "X";
        mGetCmd.clear();
        if (isCloseEvent) {
            emit closeEventProcessed();
        }
        return 1;
    } else {
        qDebug("Bad args to system!");
    }
    return 0;
}

int OplRuntime::textEditor(lua_State *)
{
    return 0;
}

QString OplRuntime::getFont(uint32_t uid, OplScreen::FontMetrics& metrics)
{
    auto uidStr = QString::number(uid, 16).toUpper();
    QString fontPath = QString(":/fonts/%1/%1.json").arg(uidStr);
    QFile f(fontPath);
    if (!f.open(QFile::ReadOnly)) {
        return QString();
    }
    auto manifest = QJsonDocument::fromJson(f.readAll());
    f.close();

    metrics.name = manifest["name"].toString();
    metrics.encoding = manifest["encoding"].toString();
    metrics.height = manifest["charh"].toInt();
    metrics.ascent = manifest["ascent"].toInt();
    metrics.descent = metrics.height - metrics.ascent; // Why do we still have this??
    metrics.maxwidth = manifest["maxwidth"].toInt();
    for (int i = 0; i < 256; i++) {
        metrics.widths[i] = manifest["widths"][i].toInt();
    }

    return QString(":/fonts/%1/%1.png").arg(uidStr);
}

int OplRuntime::printHandler(lua_State* L)
{
    size_t l = 0;
    auto s = lua_tolstring(L, 1, &l);
    fwrite(s, 1, l, stdout);
    emit debugLog(QString::fromLatin1(s, l));
    return 0;
}

void OplRuntime::drawCursor()
{
    if (mCursorDrawCmd.has_value()) {
        mScreen->beginBatchDraw();
        mScreen->draw(*mCursorDrawCmd);
        mScreen->endBatchDraw();
        mCursorDrawn = !mCursorDrawn;
    }
}

int OplRuntime::keysDown(lua_State* L)
{
    mMutex.lock();
    uint8_t bytes[20];
    for (size_t byte = 0; byte < sizeof(bytes); byte++) {
        bytes[byte] = 0;
        for (int bit = 0; bit < 8; bit++) {
            if (mKeysDown.contains(byte * 8 + bit)) {
                bytes[byte] |= (1 << bit);
            }
        }
    }
    mMutex.unlock();
    lua_pushlstring(L, (char*)bytes, sizeof(bytes));
    return 1;
}

constexpr int64_t kDebugInterval = 1 * 1000 * 1000 * 1000;

// mMutex must be held
bool OplRuntime::debugInfoStale() const
{
    bool stale = false;
    if (mRuntimeRef != LUA_NOREF && mDebugging) {
        stale = !mLastDebugInfoTime.isValid() || mLastDebugInfoTime.nsecsElapsed() > kDebugInterval;
    }
    // if (mDebugging) {
    //     qDebug("debugInfoStale = %d", stale);
    // }
    return stale;
}

void OplRuntime::updateDebugInfo(lua_State* L, bool errOnStack)
{
    ASSERT_MAIN_THREAD();

    // qDebug("updateDebugInfo");
    const int top = lua_gettop(L);

    // Check for any pending renames without an explicit module path, which means we can (hopefully) do them now
    const auto& procs = mPendingVariableRenames.value(QString());
    for (auto procIter = procs.cbegin(), procEnd = procs.cend(); procIter != procEnd; procIter++) {
        const QString& procName = procIter.key();
        const QMap<uint32_t, QString>& renames = procIter.value();
        for (auto idxIter = renames.cbegin(), idxEnd = renames.cend(); idxIter != idxEnd; idxIter++) {
            doRenameVariable(L, procName, idxIter.key(), idxIter.value());
        }
    }

    mPendingVariableRenames.remove(QString());

    lua_rawgeti(L, LUA_REGISTRYINDEX, mRuntimeRef);
    luaL_getmetafield(L, -1, "getDebugInfo");
    lua_insert(L, -2);
    auto err = pcall(L, 1, 1);
    if (err) {
        qFatal("Error fetching debug info: %s", qPrintable(*err));
    }

    opl::ProgramInfo info {};
    if (rawgetfield(L, -1, "frames") != LUA_TTABLE) {
        lua_pop(L, 2);
        return;
    }
    int i = 1;
    while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
        // Decode frames
        opl::Frame frame = {
            .ip = to_intt<uint32_t>(L, -1, "ip"),
            .ipDecode = to_string(L, -1, "ipDecode"),
            .procName = to_string(L, -1, "procName"),
            .procModule = to_string(L, -1, "nativePath"),
            .variables = {},
        };
        if (frame.procModule.isEmpty()) {
            rawgetfield(L, -1, "procModule");
            frame.procModule = mFs->getNativePath(tolocalstring(L, -1));
            lua_pop(L, 1); // procModule
        }

        int varidx = 1;
        rawgetfield(L, -1, "vars");
        while (lua_rawgeti(L, -1, varidx++) == LUA_TTABLE) {
            // Decode variables
            opl::Variable v = {
                .type = (opl::Type)to_int(L, -1, "type"),
                .address = to_intt<uint32_t>(L, -1, "address"),
                .index = to_intt<uint16_t>(L, -1, "index"),
                .name = to_string(L, -1, "name"),
                .value = {},
                .global = to_bool(L, -1, "global"),
            };
            // Check for any pending renames we haven't gotten to yet
            auto rename = mPendingVariableRenames.value(frame.procModule).value(frame.procName).value(v.index);
            if (!rename.isEmpty()) {
                v.name = rename;
            }

            rawgetfield(L, -1, "value");
            switch (v.type) {
                case opl::EWord:
                case opl::ELong:
                    v.value = lua_tointeger(L, -1);
                    break;
                case opl::EReal:
                    v.value = lua_tonumber(L, -1);
                    break;
                case opl::EString:
                    v.value = tolocalstring(L, -1);
                    break;
                case opl::EWordArray:
                case opl::ELongArray: {
                    QList<QVariant> val;
                    int i = 1;
                    while (lua_rawgeti(L, -1, i++) == LUA_TNUMBER) {
                        val.append(lua_tointeger(L, -1));
                        lua_pop(L, 1);
                    }
                    lua_pop(L, 1);
                    v.value = val;
                    break;
                }
                case opl::ERealArray: {
                    QList<QVariant> val;
                    int i = 1;
                    while (lua_rawgeti(L, -1, i++) == LUA_TNUMBER) {
                        val.append(lua_tonumber(L, -1));
                        lua_pop(L, 1);
                    }
                    lua_pop(L, 1);
                    v.value = val;
                    break;
                }
                case opl::EStringArray: {
                    QList<QVariant> val;
                    int i = 1;
                    while (lua_rawgeti(L, -1, i++) == LUA_TSTRING) {
                        val.append(tolocalstring(L, -1));
                        lua_pop(L, 1);
                    }
                    lua_pop(L, 1);
                    v.value = val;
                    break;
                }
            }
            lua_pop(L, 1); // value

            frame.variables.append(v);
            lua_pop(L, 1); // var
        }
        lua_pop(L, 3); // last var, vars, frame
        info.frames.append(frame);
    }
    lua_pop(L, 2); // Final nil from the lua_rawgeti, frames

    if (rawgetfield(L, -1, "modules") == LUA_TTABLE) {
        i = 1;
        while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
            opl::Module m = {
                .name = to_string(L, -1, "name"),
                .path = to_string(L, -1, "path"),
                .nativePath = to_string(L, -1, "nativePath"),
            };
            if (m.nativePath.isEmpty()) {
                m.nativePath = mFs->getNativePath(m.path);
            }
            info.modules.append(m);
            lua_pop(L, 1); // module

            if (mPendingVariableRenames.contains(m.nativePath)) {
                const auto& procs = mPendingVariableRenames[m.nativePath];
                // Assume that all procs currently loaded whose names match something in the module, are actually from
                // this module. This isn't _technically_ guaranteed but it's pretty unusual and we can just let
                // doRenameVariable fail in that scenario.
                for (auto procIter = procs.cbegin(), procEnd = procs.cend(); procIter != procEnd; procIter++) {
                    const QString& procName = procIter.key();
                    const QMap<uint32_t, QString>& renames = procIter.value();
                    for (auto idxIter = renames.cbegin(), idxEnd = renames.cend(); idxIter != idxEnd; idxIter++) {
                        doRenameVariable(L, procName, idxIter.key(), idxIter.value());
                    }
                }
                mPendingVariableRenames.remove(m.nativePath);
            }
        }
        lua_pop(L, 1); // final nil from lua_rawgeti
    }
    lua_pop(L, 1); // modules

    int currentDrawable = to_int(L, -1, "currentDrawable");
    int currentSprite = to_int(L, -1, "currentSprite");

    if (rawgetfield(L, -1, "drawables") == LUA_TTABLE) {
        i = 1;
        while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
            int id = to_int(L, -1, "id");
            opl::Drawable d = {
                .id = id,
                .isWindow = to_bool(L, -1, "isWindow"),
                .isColor = to_bool(L, -1, "isColor"),
                .isCurrent = id == currentDrawable,
                .bitDepth = to_int(L, -1, "bitDepth"),
                .rect = QRect(to_int(L, -1, "x"), to_int(L, -1, "y"), to_int(L, -1, "w"), to_int(L, -1, "h")),
                .opCount = to_intt<uint32_t>(L, -1, "opCount"),
                .rank = 0,
            };
            d.rank = d.isWindow ? mScreen->getRank(d.id) : 0;
            info.drawables.append(d);
            lua_pop(L, 1); // drawable
        }
        lua_pop(L, 1); // final nil from lua_rawgeti
    }       
    lua_pop(L, 1); // drawables

    if (rawgetfield(L, -1, "sprites") == LUA_TTABLE) {
        i = 1;
        while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
            int id = to_int(L, -1, "id");
            opl::Sprite s = {
                .spriteId = id,
                .windowId = to_int(L, -1, "win"),
                .origin = to_point(L, -1, "origin"),
                .isGlobal = to_bool(L, -1, "isGlobal"),
                .isCurrent = id == currentSprite,
                .isSibo = to_bool(L, -1, "isSibo"),
                .frames = {},
            };
            rawgetfield(L, -1, "frames");
            for (int f = 1; ; f++) {
                if (lua_rawgeti(L, -1, f) != LUA_TTABLE) {
                    lua_pop(L, 1);
                    break;
                }
                s.frames.append(getSpriteFrame(L));
                lua_pop(L, 1); // frame
            }
            lua_pop(L, 1); // frames
            info.sprites.append(s);
            lua_pop(L, 1); // sprite
        }
        lua_pop(L, 1); // final nil from lua_rawgeti
    }

    lua_pop(L, 2); // sprites, info
    Q_ASSERT(lua_gettop(L) == top); // Make sure stack is left balanced

    if (errOnStack) {
        if (lua_type(L, -1) == LUA_TNUMBER) {
            info.err = lua_tointeger(L, -1);
        } else {
            info.exitingError = lua_tostring(L, -1);
        }
        lua_pop(L, 1);
    }

    mMutex.lock();
    bool pauseChanged = mDebugInfo.paused != mPaused;
    info.paused = mPaused;
    mDebugInfo = std::move(info);
    mLastDebugInfoTime.start();
    mMutex.unlock();
    if (pauseChanged) {
        emit pauseStateChanged(mDebugInfo.paused);
    }
    emit debugInfoUpdated();
}

static void writePrimitive(QDebug& debug, int type, const QVariant& v)
{
    switch (type) {
        case opl::EWord:
        case opl::ELong:
            debug << v.toInt();
            break;
        case opl::EReal:
            debug << v.toDouble();
            break;
        case opl::EString:
            debug << v.toString();
            break;
        default:
            break;
    }
}

QDebug operator<<(QDebug debug, const opl::Variable& v)
{
    QDebugStateSaver saver(debug);
    switch (v.type) {
        case opl::EWord:
        case opl::ELong:
        case opl::EReal:
        case opl::EString:
            writePrimitive(debug, v.type, v.value);
            break;
        case opl::EWordArray:
        case opl::ELongArray:
        case opl::ERealArray:
        case opl::EStringArray: {
            debug.nospace() << "[";
            auto list = v.value.toList();
            for (int i = 0; i < list.count(); i++) {
                if (i > 0) {
                    debug << ", ";
                }
                writePrimitive(debug, v.type & 0xF, list[i]);
            }
            debug << "]";
            break;
        }
        default:
            break;
    }
    return debug;
}

QString OplRuntime::varToStr(const opl::Variable& v, int idx)
{
    // Qt5 didn't have QDebug::toString
    QString result;
    if (idx == -1) {
        QDebug(&result) << v;
    } else {
        QDebug d(&result);
        writePrimitive(d, v.type & 0xF, v.value.toList()[idx]);
    }
    return result;
}

void OplRuntime::updateDebugInfoIfStale()
{
    ASSERT_MAIN_THREAD();
    QMutexLocker lock(&mMutex);
    if (!mDebugging) {
        mDebugging = true;
    }
    if (!running()) {
        return;
    }
    if (debugInfoStale()) {
        bool paused = mPaused && mWaiting;
        if (paused) {
            // Debug info can't have changed since we hit the pause
        } else if (mWaiting) {
            // If mWaiting is true, we can safely unlock because the only thing that could signal it is us
            // (given we assert we're being called on the main thread)
            lock.unlock();
            updateDebugInfo(L);
            lock.relock();
        } else {
            // qDebug("Debug info stale but unable to refresh");
        }
    }
}

opl::ProgramInfo OplRuntime::getDebugInfo()
{
    updateDebugInfoIfStale();
    QMutexLocker lock(&mMutex);
    return mDebugInfo;
}

void OplRuntime::stopDebugging()
{
    // qDebug("stopDebugging");
    QMutexLocker lock(&mMutex);
    mDebugging = false;
}

void OplRuntime::printDebugInfo()
{
    auto info = getDebugInfo();

    for (const auto& module : info.modules) {
        qDebug("Module '%s' from '%s'", qPrintable(module.name), qPrintable(module.path));
    }

    for (int i = 0; i < info.frames.count(); i++) {
        const auto& frame = info.frames[i];
        auto indent = QString("|  ").repeated(i);
        qDebug("%s|- %s()", qPrintable(indent), qPrintable(frame.procName));
        for (const auto& var : frame.variables) {
            qDebug("%s|  |  %s = %s", qPrintable(indent), qPrintable(var.name), qPrintable(varToStr(var)));
        }
    }
}

void OplRuntime::setVariable(const opl::Frame& frame, const opl::Variable& variable, std::optional<int> arrayIndex, const QString& value)
{
    ASSERT_MAIN_THREAD();
    if (!isPaused()) {
        qWarning("Cannot set variables when not paused");
        return;
    }

    lua_rawgeti(L, LUA_REGISTRYINDEX, mRuntimeRef);
    luaL_getmetafield(L, -1, "setVariable");
    lua_insert(L, -2);
    pushValue(L, frame.procName);
    pushValue(L, variable.index);
    if (arrayIndex.has_value()) {
        pushValue(L, *arrayIndex);
    } else {
        lua_pushnil(L);
    }
    pushValue(L, value);

    auto err = pcall(5, 0);
    if (err) {
        qWarning("Error setting variable: %s", qPrintable(*err));
    }

    mLastDebugInfoTime.invalidate(); // Marks debug info as stale
    updateDebugInfo(L);
}

void OplRuntime::renameVariable(const QString& proc, uint32_t index, const QString& newName)
{
    renameVariable(QString(), proc, index, newName);
}

namespace {

QJsonObject readJson(const QString& path)
{
    QFile f(path);
    QJsonObject val;
    if (f.open(QFile::ReadOnly)) {
        auto jsonData = f.readAll();
        f.close();
        val = QJsonDocument::fromJson(jsonData).object();
    }
    if (val.isEmpty()) {
        qWarning("Couldn't read JSON from %s", qPrintable(path));
    }
    return val;
}

} // end namespace

void OplRuntime::addSymbolsFromFile(const QString& moduleNativePath, const QString& path)
{
    ASSERT_MAIN_THREAD();
    auto symbols = readJson(path);
    if (symbols.isEmpty()) {
        return;
    }
    const auto procs = symbols["procs"].toObject();
    for (auto procIter = procs.begin(), procEnd = procs.end(); procIter != procEnd; procIter++) {
        QString procName = procIter.key();
        const auto vars = procIter.value().toObject();
        for (auto varIter = vars.begin(), varEnd = vars.end(); varIter != varEnd; varIter++) {
            QString var = varIter.key();
            bool ok = false;
            uint32_t index = var.toUInt(&ok, 16);
            if (ok) {
                QString newName = varIter.value().toString();
                auto suff = newName.right(1);
                if (suff == "%" || suff == "&" || suff == "$") {
                    newName = newName.left(newName.length() - 1);
                }
                renameVariable(moduleNativePath, procName, index, newName);
            } else {
                // A label or similar, ignore
            }
        }
    }
}

void OplRuntime::renameVariable(const QString& moduleNativePath, const QString& proc, uint32_t index, const QString& newName)
{
    ASSERT_MAIN_THREAD();
    QMutexLocker lock(&mMutex);
    mLastDebugInfoTime.invalidate(); // Marks debug info as stale
    bool waiting = mWaiting;
    lock.unlock();
    if (waiting && moduleNativePath.isEmpty()) {
        doRenameVariable(L, proc, index, newName);
        updateDebugInfo(L);
    } else {
        // qDebug("OplRuntime pending rename %s %04X = %s", qPrintable(proc), index, qPrintable(newName));
        mPendingVariableRenames[moduleNativePath][proc][index] = newName;
    }
}

void OplRuntime::doRenameVariable(lua_State* L, const QString& proc, uint32_t index, const QString& newName)
{
    lua_rawgeti(L, LUA_REGISTRYINDEX, mRuntimeRef);
    luaL_getmetafield(L, -1, "renameVariable");
    lua_insert(L, -2);
    pushValue(L, proc);
    pushValue(L, index);
    pushValue(L, newName);
    auto err = pcall(L, 4, 0);
    if (err) {
        qWarning("Error renaming variable: %s", qPrintable(*err));
    }
}

bool OplRuntime::isPaused() const
{
    QMutexLocker lock(&mMutex);
    // We're not actually paused until both mPaused is set and mWaiting
    return mPaused && mWaiting;
}

void OplRuntime::pause()
{
    ASSERT_MAIN_THREAD();
    QMutexLocker lock(&mMutex);
    mPaused = true;
    bool alreadyWaiting = mWaiting;
    lock.unlock();
    if (alreadyWaiting) {
        // We are now in pause state
        updateDebugInfo(L);
    }
}

void OplRuntime::unpause()
{
    ASSERT_MAIN_THREAD();
    mMutex.lock();
    if (!mPaused) {
        mMutex.unlock();
        return;
    }
    mPaused = false;
    bool wasWaiting = mWaiting;
    if (mWaiting) {
        // No need to recalculate debug info it can't've changed since pausing
        Q_ASSERT(mDebugInfo.paused);
        mDebugInfo.paused = false;
        mDebugInfo.err = std::nullopt;
        mLastDebugInfoTime.start();
    }
    unlockAndSignalIfWaiting();
    if (wasWaiting) {
        emit pauseStateChanged(false);
        emit debugInfoUpdated();
    }
}

QString OplRuntime::aifForAppPath(const QString& path)
{
    auto lpath = path.toLower();
    if (lpath.endsWith(".opa")) {
        return path; // The OPA is also the 'AIF'
    }
    if (lpath.endsWith(".app")) {
        QDir dir = QFileInfo(path).dir();
        dir.setFilter(QDir::Readable | QDir::Files);
        dir.setNameFilters({"*.aif"}); // Name filters are case insensitive
        auto aifs = dir.entryList();
        if (aifs.count() == 1) {
            return QFileInfo(dir, aifs[0]).filePath();
        }
    }
    return QString();
}

bool OplRuntime::opoIsSibo(const QString& nativePath)
{
    QFile f(nativePath);
    if (f.open(QFile::ReadOnly)) {
        auto header = f.read(15);
        return header == "OPLObjectFile**";
    }
    return false;
}

QVector<OplRuntime::Line> OplRuntime::decompile(const QString& path, const QString& symbolsPath,
    const QVector<opl::NameOverride>& renames)
{
    Q_ASSERT(!running());
    QFile f(path);
    if (!f.open(QFile::ReadOnly)) {
        qWarning("Failed to open module %s", qPrintable(path));
        return {};
    }
    auto data = f.readAll();
    f.close();

    QString aifPath = aifForAppPath(path);

    pushValue(L, data);
    
    // See what era it is, so we can correctly decode character set of literal strings
    require(L, "recognizer");
    rawgetfield(L, -1, "recognize");
    lua_remove(L, -2);
    lua_pushvalue(L, -2);
    auto err = pcall(1, 1);
    QString era;
    if (!err) {
        era = to_string(L, -1, "era");
    }
    auto stringCodec = codecForEra(era);

    require(L, "decompiler");
    rawgetfield(L, -1, "decompileFile");
    lua_remove(L, -2);
    pushValue(L, data);
    pushValue(L, path);

    if (symbolsPath.isEmpty()) {
        lua_pushnil(L);
    } else {
        QJsonObject val = readJson(symbolsPath);
        if (!val.isEmpty()) {
            val["path"] = symbolsPath;
            pushValue(L, QVariant(val.toVariantMap()));
        } else {
            lua_pushnil(L);
        }
    }

    lua_newtable(L); // renames
    if (renames.count()) {
        for (const auto& override : renames) {
            if (rawgetfield(L, -1, qPrintable(override.proc)) == LUA_TNIL) {
                lua_pop(L, 1); // the nil
                lua_newtable(L);
                pushValue(L, override.proc);
                lua_pushvalue(L, -2); // pushes the new table
                lua_rawset(L, -4); // renames[override.proc] = {}
            }
            pushValue(L, QString("%1").arg(override.index, 4, 16, QLatin1Char('0')).toUpper());
            pushValue(L, override.newName);
            lua_rawset(L, -3); // renames[proc][index] = override.newName
            lua_pop(L, 1); // renames[proc]
        }
    }

    if (aifPath.isEmpty()) {
        lua_pushnil(L);
    } else {
        QFile af(aifPath);
        if (!af.open(QFile::ReadOnly)) {
            qWarning("Failed to open AIF file %s", qPrintable(aifPath));
            lua_pushnil(L);
        } else {
            auto aifData = af.readAll();
            af.close();
            pushValue(L, aifData);
        }
    }

    err = pcall(5, 2);
    if (err) {
        qWarning("decompile errored: %s", qPrintable(*err));
        return {};
    } else if (lua_isnil(L, -2)) {
        qWarning("decompile failed: %s", luaL_tolstring(L, -1, NULL));
        lua_pop(L, 3); // tolstring, the 2 results
        return {};
    }
    lua_pop(L, 1); // no error so pop the nil errstr
    QVector<Line> result;
    int i = 1;
    while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
        lua_rawgeti(L, -1, 1); // addr
        int hasAddr = 0;
        uint32_t addr = (uint32_t)lua_tointegerx(L, -1, &hasAddr);
        if (!hasAddr) {
            addr = 0xFFFFFFFF;
        }
        lua_pop(L, 1); // addr
        lua_rawgeti(L, -1, 2); // line text
        result.append({addr, stringCodec->toUnicode(lua_tostring(L, -1))});
        lua_pop(L, 2); // line text, line array
    }
    lua_pop(L, 1); // decompileFile result
    return result;
}

void OplRuntime::setBreakOnError(bool flag)
{
    QMutexLocker lock(&mMutex);
    mBreakOnErr = flag;
}

bool OplRuntime::breakOnError() const
{
    QMutexLocker lock(&mMutex);
    return mBreakOnErr;
}

void OplRuntime::stepOut()
{
    if (isPaused()) {
        mMutex.lock();
        mStepMode = SteppingOut;
        mSteppingLevel = mCurrentLevel;
        mMutex.unlock();
        unpause();
    }
}

void OplRuntime::stepIn(uint32_t limit)
{
    if (isPaused()) {
        mMutex.lock();
        mStepMode = SteppingIn;
        mSteppingLevel = mCurrentLevel;
        uint32_t currentAddr = mDebugInfo.frames.count() ? mDebugInfo.frames.last().ip : 0;
        mStepLimit = {currentAddr, limit};
        mMutex.unlock();
        unpause();
    }
}

void OplRuntime::singleStep()
{
    if (isPaused()) {
        mMutex.lock();
        mStepMode = SingleStepping;
        mSteppingLevel = mCurrentLevel;
        mMutex.unlock();
        unpause();
    }
}

void OplRuntime::stepOver(uint32_t limit)
{
    if (isPaused()) {
        mMutex.lock();
        mStepMode = SteppingOver;
        mSteppingLevel = mCurrentLevel;
        uint32_t currentAddr = mDebugInfo.frames.count() ? mDebugInfo.frames.last().ip : 0;
        mStepLimit = {currentAddr, limit};
        mMutex.unlock();
        unpause();
    }
}

bool OplRuntime::ignoreFocusEvents() const
{
    return mIgnoreFocusEvents;
}

void OplRuntime::setIgnoreFocusEvents(bool flag)
{
    mIgnoreFocusEvents = flag;
}

void OplRuntime::setBreakpoint(const QString& moduleNativePath, uint32_t addr)
{
    QMutexLocker lock(&mMutex);
    auto addrListIter = mBreakpoints.find(addr);
    if (addrListIter == mBreakpoints.end()) {
        QVector<QString> addrList;
        addrList.append(moduleNativePath);
        mBreakpoints.insert(addr, std::move(addrList));
    } else {
        addrListIter->append(moduleNativePath);
    }
}

void OplRuntime::clearBreakpoint(const QString& moduleNativePath, uint32_t addr)
{
    QMutexLocker lock(&mMutex);
    auto addrListIter = mBreakpoints.find(addr);
    if (addrListIter != mBreakpoints.end()) {
        auto found = addrListIter->indexOf(moduleNativePath);
        if (found != -1) {
            addrListIter->remove(found);
        }
    }
}

void OplRuntime::configureBreakpoint(const QString& moduleNativePath, uint32_t addr, bool set)
{
    qDebug("configureBreakpoint %s %d %d", qPrintable(moduleNativePath), addr, (int)set);
    if (set) {
        setBreakpoint(moduleNativePath, addr);
    } else {
        clearBreakpoint(moduleNativePath, addr);
    }
}

QMap<QString, QVector<uint32_t>> OplRuntime::getBreakpoints() const
{
    QMap<QString, QVector<uint32_t>> result;
    QMutexLocker lock(&mMutex);
    for (auto iter = mBreakpoints.begin(), endIter = mBreakpoints.end(); iter != endIter; iter++) {
        for (const QString& nativePath : iter.value()) {
            result[nativePath].append(iter.key());
        }
    }
    return result;
}

QSet<uint32_t> OplRuntime::getModuleBreakpoints(const QString& moduleNativePath) const
{
    QSet<uint32_t> result;
    QMutexLocker lock(&mMutex);
    for (auto iter = mBreakpoints.begin(), endIter = mBreakpoints.end(); iter != endIter; iter++) {
        for (const QString& nativePath : iter.value()) {
            if (nativePath == moduleNativePath) {
                result.insert(iter.key());
            }
        }
    }
    return result;
}

void OplRuntime::clearAllBreakpoints()
{
    QMutexLocker lock(&mMutex);
    mBreakpoints = {};
}

void OplRuntime::flushGraphicsOps()
{
    ASSERT_MAIN_THREAD();
    if (!isPaused()) {
        qWarning("Cannot flush unless paused");
        return;
    }

    lua_rawgeti(L, LUA_REGISTRYINDEX, mRuntimeRef);
    luaL_getmetafield(L, -1, "getBufferedGraphicsOps");
    lua_insert(L, -2);
    auto err = pcall(1, 1);
    if (err) {
        qWarning("Error fetching graphics ops: %s", qPrintable(*err));
        return;
    }
    
    // For simplicity (read: don't wanna refactor drawMainThread to work on relative indexes) push a new stack frame
    lua_pushlightuserdata(L, this);
    lua_pushcclosure(L, drawMainThread_s, 1);
    lua_insert(L, -2); // Push fn behind ops
    lua_call(L, 1, 0);

    updateDebugInfo(L);
}

void OplRuntime::setHeapCheck(bool flag)
{
    ASSERT_MAIN_THREAD();
    QMutexLocker lock(&mMutex);
    if (mWaiting) {
        // We can do it now
        mPendingSetHeapCheck = std::nullopt;
        lock.unlock();
        doSetHeapCheck(L, flag);
    } else {
        mPendingSetHeapCheck = flag;
    }
}

void OplRuntime::doSetHeapCheck(lua_State* L, bool flag)
{
    mHeapCheckEnabled = flag;
    lua_rawgeti(L, LUA_REGISTRYINDEX, mRuntimeRef);
    luaL_getmetafield(L, -1, "setHeapCheck");
    lua_insert(L, -2);
    lua_pushboolean(L, flag);
    auto err = pcall(L, 2, 0);
    if (err) {
        qWarning("Error calling setHeapCheck: %s", qPrintable(*err));
    }
}

OplRuntime::FolderAnalysis OplRuntime::analyzeAppFolder(const QString& path)
{
    Q_ASSERT(!running());
    CHECK_STACK_BALANCED(L);

    FolderAnalysis result;

    require(L, "sis");
    lua_getfield(L, -1, "inferLayoutFromFiles");
    lua_remove(L, -2); // sis

    lua_newtable(L); // files
    require(L, "recognizer");
    lua_getfield(L, -1, "recognize");
    lua_remove(L, -2); // recognizer

    QDir dir(path);
    QDirIterator iter(dir, QDirIterator::Subdirectories);
    int i = 1;
    while (iter.hasNext()) {
        iter.next();
        QFileInfo info(iter.filePath());
        if (info.isFile()) {
            auto filePath = info.filePath();
            auto relPath = dir.relativeFilePath(filePath).replace("/", "\\");
            QFile f(filePath);
            if (!f.open(QFile::ReadOnly)) {
                qWarning("Failed to open %s", qPrintable(filePath));
                continue;
            }
            auto data = f.readAll();
            f.close();
            lua_pushvalue(L, -1); // recognize
            pushValue(L, data);
            auto err = pcall(1, 1);
            if (err) {
                qWarning("recognize failed on %s: %s", qPrintable(filePath), qPrintable(*err));
                continue;
            }
            if (lua_isnil(L, -1)) {
                lua_pop(L, 1);
                lua_newtable(L);
                pushValue(L, "unknown");
                lua_setfield(L, -2, "type");
            }
            pushValue(L, relPath);
            lua_setfield(L, -2, "path"); // recognizeResult.path = filePath
            lua_rawseti(L, -3, i++); // files[i] = recognizeResult
        }
    }
    lua_pop(L, 1); // recognize

    auto err = pcall(1, 1); // sis.inferLayoutFromFiles(files)
    if (err) {
        qWarning("inferLayoutFromFiles on %s failed: %s", qPrintable(path), qPrintable(*err));
        return result;
    }

    result.era = to_string(L, -1, "era");
    result.appName = to_string(L, -1, "appName");
    result.appCaption = to_string(L, -1, "appCaption");
    result.uid = to_intt<uint32_t>(L, -1, "uid");

    i = 1;
    while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
        int t = lua_rawgeti(L, -1, 1);
        Q_ASSERT(t == LUA_TSTRING);
        QString src(lua_tostring(L, -1));
        lua_pop(L, 1);

        t = lua_rawgeti(L, -1, 2);
        Q_ASSERT(t == LUA_TSTRING);
        QString dest(lua_tostring(L, -1));
        lua_pop(L, 1);
        
        FileRename rename = {
            .nativePath = src,
            .devicePath = dest
        };
        result.files.push_back(rename);

        lua_pop(L, 1);
    }
    lua_pop(L, 2); // last result from lua_rawgeti, results

    return result;
}

std::optional<QString> OplRuntime::pcall(int nargs, int nret)
{
    return pcall(L, nargs, nret);
}

std::optional<QString> OplRuntime::pcall(lua_State* L, int nargs, int nret)
{
    int tracebackPos = lua_gettop(L) - nargs;
    lua_pushcfunction(L, traceback);
    lua_insert(L, tracebackPos); // Put traceback immediately prior to fn being called
    int err = lua_pcall(L, nargs, nret, tracebackPos);
    if (err) {
        QString errStr(luaL_tolstring(L, -1, nullptr));
        lua_pop(L, 3); // tolstring, err, traceback
        return errStr;
    } else {
        lua_remove(L, tracebackPos);
        return std::nullopt;
    }
}

QString OplRuntime::makePackageFile(const OplRuntime::FolderAnalysis& info)
{
    Q_ASSERT(!running());
    CHECK_STACK_BALANCED(L);
    require(L, "sis");
    lua_getfield(L, -1, "makePackageFile");
    lua_remove(L, -2); // sis

    lua_newtable(L); // actions
    setValue(L, "era", info.era);
    if (info.uid) {
        setValue(L, "uid", info.uid);
    }
    if (!info.appCaption.isEmpty()) {
        setValue(L, "appCaption", info.appCaption);
    }
    if (!info.appName.isEmpty()) {
        setValue(L, "appName", info.appName);
    }
    if (!info.version.isEmpty()) {
        setValue(L, "version", info.version);
    }
    
    int i = 1;
    for (const auto& file : info.files) {
        lua_newtable(L);
        pushValue(L, file.nativePath);
        lua_rawseti(L, -2, 1);
        pushValue(L, file.devicePath);
        lua_rawseti(L, -2, 2);
        lua_rawseti(L, -2, i++); // result[i++] = file
    }

    // int err = lua_pcall(L, 1, 1, 0);
    auto err = pcall(1, 1);
    if (err) {
        qWarning("makePackageFile failed: %s", qPrintable(*err));
        return QString();
    }
    QString result(lua_tostring(L, -1));
    lua_pop(L, 1);
    return result;
}

QByteArray OplRuntime::makeSis(const QString& packageFileData, const QString& basePath)
{
    Q_ASSERT(!running());
    CHECK_STACK_BALANCED(L);
    require(L, "sis"); // 1: sis

    lua_getfield(L, -1, "pkgToManifest");
    pushValue(L, packageFileData);
    auto err = pcall(1, 1); // pushes manifest
    if (err) {
        qDebug("pkgToManifest failed: %s", qPrintable(*err));
        lua_pop(L, 1); // sis
        return QByteArray();
    }

    QDir baseDir(basePath);

    // Now fill in data for each of the files in the resulting manifest
    int i = 1;
    lua_getfield(L, -1, "files");
    while (lua_rawgeti(L, -1, i++) == LUA_TTABLE) {
        // pushes file
        lua_newtable(L); // data
        lua_getfield(L, -2, "src");
        int srcidx = 0;
        while (lua_rawgeti(L, -1, ++srcidx) == LUA_TSTRING) {
            QString fileSrc(lua_tostring(L, -1));
            lua_pop(L, 1); // path

            QString path = baseDir.filePath(fileSrc.replace("\\", "/"));
            QFile f(path);
            if (!f.open(QFile::ReadOnly)) {
                qWarning("Failed to open %s", qPrintable(path));
                lua_pop(L, 6); // src, data, file, files, manifest, sis
                return QByteArray();
            }
            auto data = f.readAll();
            pushValue(L, data);
            lua_rawseti(L, -3, srcidx); // data[srcidx] = data
        }
        lua_pop(L, 2); // last lua_rawgeti, src
        lua_setfield(L, -2, "data"); // file.data = data
        lua_pop(L, 1); // file
    }
    lua_pop(L, 2); // last lua_rawgeti, files

    // Now we can actually make the SIS file
    lua_getfield(L, -2, "makeSis");
    lua_insert(L, -2); // put makeSis fn behind manifest
    err = pcall(1, 1);
    if (err) {
        qWarning("makeSis failed: %s", qPrintable(*err));
        lua_pop(L, 1); // sis
        return QByteArray();
    }

    QByteArray result = to_bytearray(L, -1);
    lua_pop(L, 2); // result, sis
    return result;
}

namespace {

int noop(lua_State*) {
    return 0;
}

int notimpl(lua_State* L) {
    lua_pushstring(L, "notimplemented");
    return 1;
}

int yarp(lua_State* L) {
    lua_pushboolean(L, true);
    return 1;
}

int inst(lua_State* L) {
    lua_newtable(L);
    setValue(L, "type", "install");
    setValue(L, "lang", "en_GB");
    return 1;
}

} // end namespace

// This is intended for quiet (non-interactive) installs only; if the SIS might want to ask the user a question then use runInstaller()
// instead.
bool OplRuntime::quietInstallSis(const QString& sisFileName, const QByteArray& sisFile, const QString& sysPath)
{
    Q_ASSERT(!running());
    CHECK_STACK_BALANCED(L);
    if (sysPath.isEmpty()) {
        qDebug("No install path!");
        return false;
    }

    setDeviceTypeFromSisInfo(doGetSisInfo(sisFile));
    QString drive = QString("%1").arg((char)mainDrive());
    QString drvPath = QFileInfo(QDir(sysPath), drive.toLower()).filePath();
    mFs->addMapping((char)mainDrive(), drvPath, true);

    require(L, "sis");
    lua_getfield(L, -1, "installSis");
    lua_remove(L, -2); // sis
    pushValue(L, sisFileName);
    pushValue(L, sisFile);
    mFs->makeFsIoHandlerBridge(L);
    SET_FN(L, "sisInstallBegin", inst);
    SET_FN(L, "sisInstallRun", noop);
    SET_FN(L, "sisInstallQuery", yarp);
    SET_FN(L, "sisInstallRollback", noop);
    SET_FN(L, "sisInstallComplete", noop);
    SET_FN(L, "sisGetStubs", notimpl);
    lua_pushboolean(L, !isSibo()); // install stub

    auto err = pcall(4, 0);
    if (err) {
        qWarning("Install failed: %s", qPrintable(*err));
        return false;
    }
    return true;
}

#include <stdint.h>
#include <stdio.h>
#include <wchar.h>
#include <Windows.h>

#include "flutter_pty.h"

#include "include/dart_api.h"
#include "include/dart_api_dl.h"
#include "include/dart_native_api.h"

// Promptorium fork (SPEC-140 R4): the strings come from Dart as UTF-8 and
// become UTF-16 with MultiByteToWideChar (the original copied byte by byte,
// which broke every path or argument with an accent).
static LPWSTR utf8_to_wide(const char *text)
{
    if (text == NULL)
    {
        return NULL;
    }

    int length = MultiByteToWideChar(CP_UTF8, 0, text, -1, NULL, 0);

    if (length <= 0)
    {
        return NULL;
    }

    LPWSTR wide = malloc(length * sizeof(WCHAR));

    if (wide == NULL)
    {
        return NULL;
    }

    MultiByteToWideChar(CP_UTF8, 0, text, -1, wide, length);

    return wide;
}

// Appends [arg] to [out] quoted by the rules of CommandLineToArgvW (and of
// the C runtime): quotes only when needed, backslashes doubled before a
// quote. [out] NULL only counts. Returns the characters written.
static size_t append_quoted(LPWSTR out, LPCWSTR arg)
{
    size_t n = 0;
    BOOL needs = arg[0] == 0 || wcspbrk(arg, L" \t\n\v\"") != NULL;

    if (!needs)
    {
        size_t len = wcslen(arg);
        if (out != NULL)
        {
            memcpy(out, arg, len * sizeof(WCHAR));
        }
        return len;
    }

    if (out != NULL)
    {
        out[n] = L'"';
    }
    n++;

    for (const WCHAR *c = arg;; c++)
    {
        size_t slashes = 0;

        while (*c == L'\\')
        {
            slashes++;
            c++;
        }

        size_t repeat = slashes;

        if (*c == 0)
        {
            repeat = slashes * 2;
        }
        else if (*c == L'"')
        {
            repeat = slashes * 2 + 1;
        }

        for (size_t i = 0; i < repeat; i++)
        {
            if (out != NULL)
            {
                out[n] = L'\\';
            }
            n++;
        }

        if (*c == 0)
        {
            break;
        }

        if (out != NULL)
        {
            out[n] = *c;
        }
        n++;
    }

    if (out != NULL)
    {
        out[n] = L'"';
    }
    n++;

    return n;
}

// The command line is argv quoted and joined. argv[0] is already the
// executable (lib/flutter_pty.dart), so [executable] is not written again:
// the original wrote it twice ("claude claude --resume id").
static LPWSTR build_command(char *executable, char **arguments)
{
    char *single[2] = {executable, NULL};
    char **argv = (arguments != NULL && arguments[0] != NULL) ? arguments : single;

    int count = 0;
    while (argv[count] != NULL)
    {
        count++;
    }

    LPWSTR *wide = calloc(count + 1, sizeof(LPWSTR));

    if (wide == NULL)
    {
        return NULL;
    }

    size_t length = 0;

    for (int i = 0; i < count; i++)
    {
        wide[i] = utf8_to_wide(argv[i]);

        if (wide[i] == NULL)
        {
            wide[i] = _wcsdup(L"");
        }

        length += append_quoted(NULL, wide[i]) + 1;
    }

    LPWSTR command = malloc((length + 1) * sizeof(WCHAR));

    if (command != NULL)
    {
        size_t n = 0;

        for (int i = 0; i < count; i++)
        {
            if (i > 0)
            {
                command[n++] = L' ';
            }
            n += append_quoted(command + n, wide[i]);
        }

        command[n] = 0;
    }

    for (int i = 0; i < count; i++)
    {
        free(wide[i]);
    }
    free(wide);

    return command;
}

static LPWSTR build_environment(char **environment)
{
    size_t length = 0;
    int count = 0;

    if (environment != NULL)
    {
        while (environment[count] != NULL)
        {
            int n = MultiByteToWideChar(CP_UTF8, 0, environment[count], -1, NULL, 0);
            length += n > 0 ? n : 1;
            count++;
        }
    }

    LPWSTR block = malloc((length + 1) * sizeof(WCHAR));

    if (block == NULL)
    {
        return NULL;
    }

    size_t i = 0;

    for (int j = 0; j < count; j++)
    {
        int n = MultiByteToWideChar(CP_UTF8, 0, environment[j], -1, block + i, (int)(length + 1 - i));

        if (n <= 0)
        {
            block[i] = 0;
            n = 1;
        }

        // n counts the terminating zero: each entry ends in one.
        i += n;
    }

    block[i] = 0;

    return block;
}

static LPWSTR build_working_directory(char *working_directory)
{
    return utf8_to_wide(working_directory);
}

typedef struct ReadLoopOptions
{
    HANDLE fd;

    Dart_Port port;

    HANDLE hMutex;

    BOOL ackRead;

} ReadLoopOptions;

static DWORD WINAPI read_loop(LPVOID arg)
{
    ReadLoopOptions *options = (ReadLoopOptions *)arg;

    char buffer[1024];

    while (1)
    {
        DWORD readlen = 0;

        if (options->ackRead)
        {
            WaitForSingleObject(options->hMutex, INFINITE);
        }

        BOOL ok = ReadFile(options->fd, buffer, sizeof(buffer), &readlen, NULL);

        if (!ok)
        {
            break;
        }

        if (readlen <= 0)
        {
            break;
        }

        Dart_CObject result;
        result.type = Dart_CObject_kTypedData;
        result.value.as_typed_data.type = Dart_TypedData_kUint8;
        result.value.as_typed_data.length = readlen;
        result.value.as_typed_data.values = (uint8_t *)buffer;

        Dart_PostCObject_DL(options->port, &result);
    }

    return 0;
}

static void start_read_thread(HANDLE fd, Dart_Port port, HANDLE mutex, BOOL ackRead)
{
    ReadLoopOptions *options = malloc(sizeof(ReadLoopOptions));

    options->fd = fd;
    options->port = port;
    options->hMutex = mutex;
    options->ackRead = ackRead;

    DWORD thread_id;

    HANDLE thread = CreateThread(NULL, 0, read_loop, options, 0, &thread_id);

    if (thread == NULL)
    {
        free(options);
    }
}

typedef struct WaitExitOptions
{
    HANDLE pid;

    HPCON hPty;

    Dart_Port port;

    HANDLE hMutex;
} WaitExitOptions;

static DWORD WINAPI wait_exit_thread(LPVOID arg)
{
    WaitExitOptions *options = (WaitExitOptions *)arg;

    DWORD exit_code = 0;

    WaitForSingleObject(options->pid, INFINITE);

    GetExitCodeProcess(options->pid, &exit_code);

    CloseHandle(options->pid);

    // Closing the pseudo console ends the read loop (ReadFile returns once
    // the console's side is gone); without it the output never closed.
    ClosePseudoConsole(options->hPty);

    CloseHandle(options->hMutex);

    // NTSTATUS codes (0xC000013A, Ctrl+C) as the negative int Dart's
    // Process.exitCode gives on Windows.
    Dart_PostInteger_DL(options->port, (int32_t)exit_code);

    return 0;
}

static void start_wait_exit_thread(HANDLE pid, HPCON hPty, Dart_Port port, HANDLE mutex)
{
    WaitExitOptions *options = malloc(sizeof(WaitExitOptions));

    options->pid = pid;
    options->hPty = hPty;
    options->port = port;
    options->hMutex = mutex;

    DWORD thread_id;

    HANDLE thread = CreateThread(NULL, 0, wait_exit_thread, options, 0, &thread_id);

    if (thread == NULL)
    {
        free(options);
    }
}

typedef struct PtyHandle
{
    PHANDLE inputWriteSide;

    PHANDLE outputReadSide;

    HPCON hPty;

    DWORD dwProcessId;

    BOOL ackRead;

    HANDLE hMutex;

} PtyHandle;

char *error_message = NULL;

FFI_PLUGIN_EXPORT PtyHandle *pty_create(PtyOptions *options)
{
    HANDLE inputReadSide = NULL;
    HANDLE inputWriteSide = NULL;

    HANDLE outputReadSide = NULL;
    HANDLE outputWriteSide = NULL;

    if (!CreatePipe(&inputReadSide, &inputWriteSide, NULL, 0))
    {
        error_message = "Failed to create input pipe";
        return NULL;
    }

    if (!CreatePipe(&outputReadSide, &outputWriteSide, NULL, 0))
    {
        error_message = "Failed to create output pipe";
        return NULL;
    }

    COORD size;

    size.X = options->cols;
    size.Y = options->rows;

    HPCON hPty;

    HRESULT result = CreatePseudoConsole(size, inputReadSide, outputWriteSide, 0, &hPty);

    if (FAILED(result))
    {
        error_message = "Failed to create pseudo console";
        return NULL;
    }

    STARTUPINFOEXW startupInfo;

    ZeroMemory(&startupInfo, sizeof(startupInfo));
    startupInfo.StartupInfo.cb = sizeof(startupInfo);

    startupInfo.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startupInfo.StartupInfo.hStdInput = NULL;
    startupInfo.StartupInfo.hStdOutput = NULL;
    startupInfo.StartupInfo.hStdError = NULL;

    SIZE_T bytesRequired;
    InitializeProcThreadAttributeList(NULL, 1, 0, &bytesRequired);
    startupInfo.lpAttributeList = (PPROC_THREAD_ATTRIBUTE_LIST)malloc(bytesRequired);

    BOOL ok = InitializeProcThreadAttributeList(startupInfo.lpAttributeList, 1, 0, &bytesRequired);

    if (!ok)
    {
        error_message = "Failed to initialize proc thread attribute list";
        return NULL;
    }

    ok = UpdateProcThreadAttribute(startupInfo.lpAttributeList,
                                   0,
                                   PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                                   hPty,
                                   sizeof(hPty),
                                   NULL,
                                   NULL);

    if (!ok)
    {
        error_message = "Failed to update proc thread attribute list";
        return NULL;
    }

    LPWSTR command = build_command(options->executable, options->arguments);

    LPWSTR environment_block = build_environment(options->environment);

    LPWSTR working_directory = build_working_directory(options->working_directory);

    PROCESS_INFORMATION processInfo;
    ZeroMemory(&processInfo, sizeof(processInfo));

    ok = CreateProcessW(NULL,
                        command,
                        NULL,
                        NULL,
                        FALSE,
                        EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                        environment_block,
                        working_directory,
                        &startupInfo.StartupInfo,
                        &processInfo);

    if (command != NULL)
    {
        free(command);
    }

    if (environment_block != NULL)
    {
        free(environment_block);
    }

    if (working_directory != NULL)
    {
        free(working_directory);
    }

    DeleteProcThreadAttributeList(startupInfo.lpAttributeList);
    free(startupInfo.lpAttributeList);

    if (!ok)
    {
        static char message[96];
        snprintf(message, sizeof(message), "Failed to create process (error %lu)", GetLastError());
        error_message = message;
        ClosePseudoConsole(hPty);
        CloseHandle(inputReadSide);
        CloseHandle(outputWriteSide);
        CloseHandle(inputWriteSide);
        CloseHandle(outputReadSide);
        return NULL;
    }

    CloseHandle(processInfo.hThread);

    // The pseudo console holds its own copies of these ends.
    CloseHandle(inputReadSide);
    CloseHandle(outputWriteSide);

    HANDLE mutex = CreateSemaphore(
        NULL, // default security attributes
        1,    // initial count
        1,    // maximum count
        NULL);

    start_read_thread(outputReadSide, options->stdout_port, mutex, options->ackRead);

    start_wait_exit_thread(processInfo.hProcess, hPty, options->exit_port, mutex);

    PtyHandle *pty = malloc(sizeof(PtyHandle));

    if (pty == NULL)
    {
        error_message = "Failed to allocate pty handle";
        return NULL;
    }

    pty->inputWriteSide = inputWriteSide;
    pty->outputReadSide = outputReadSide;
    pty->hPty = hPty;
    pty->dwProcessId = processInfo.dwProcessId;
    pty->ackRead = options->ackRead;
    pty->hMutex = mutex;

    return pty;
}

FFI_PLUGIN_EXPORT void pty_write(PtyHandle *handle, char *buffer, int length)
{
    DWORD bytesWritten;

    WriteFile(handle->inputWriteSide, buffer, length, &bytesWritten, NULL);

    FlushFileBuffers(handle->inputWriteSide);

    return;
}

FFI_PLUGIN_EXPORT void pty_ack_read(PtyHandle *handle)
{
    if (handle->ackRead)
    {
        ReleaseSemaphore(handle->hMutex, 1, NULL);
    }
}

FFI_PLUGIN_EXPORT int pty_resize(PtyHandle *handle, int rows, int cols)
{
    COORD size;

    size.X = cols;
    size.Y = rows;

    return ResizePseudoConsole(handle->hPty, size);
}

FFI_PLUGIN_EXPORT int pty_getpid(PtyHandle *handle)
{
    return (int)handle->dwProcessId;
}

FFI_PLUGIN_EXPORT char *pty_error()
{
    return error_message;
}

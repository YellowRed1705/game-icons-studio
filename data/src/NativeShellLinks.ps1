# NativeShellLinks.ps1
# Uses the Unicode IShellLinkW/IPersistFile COM interfaces instead of the
# legacy WScript.Shell shortcut wrapper, which is unreliable for non-ASCII
# shortcut paths on some Windows PowerShell/Windows Script Host builds.

if (-not ('GIS.NativeShellLinkApi' -as [type])) {
    $nativeSource = @'
using System;
using System.Text;
using System.Runtime.InteropServices;

namespace GIS
{
    [ComImport, Guid("000214F9-0000-0000-C000-000000000046"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IShellLinkW
    {
        [PreserveSig] int GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder path, int cch, IntPtr findData, uint flags);
        [PreserveSig] int GetIDList(out IntPtr pidl);
        [PreserveSig] int SetIDList(IntPtr pidl);
        [PreserveSig] int GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder name, int cch);
        [PreserveSig] int SetDescription([MarshalAs(UnmanagedType.LPWStr)] string name);
        [PreserveSig] int GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder directory, int cch);
        [PreserveSig] int SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string directory);
        [PreserveSig] int GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder arguments, int cch);
        [PreserveSig] int SetArguments([MarshalAs(UnmanagedType.LPWStr)] string arguments);
        [PreserveSig] int GetHotkey(out short hotkey);
        [PreserveSig] int SetHotkey(short hotkey);
        [PreserveSig] int GetShowCmd(out int showCommand);
        [PreserveSig] int SetShowCmd(int showCommand);
        [PreserveSig] int GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder iconPath, int cch, out int iconIndex);
        [PreserveSig] int SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string iconPath, int iconIndex);
        [PreserveSig] int SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string path, uint reserved);
        [PreserveSig] int Resolve(IntPtr window, uint flags);
        [PreserveSig] int SetPath([MarshalAs(UnmanagedType.LPWStr)] string path);
    }

    [ComImport, Guid("0000010B-0000-0000-C000-000000000046"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IPersistFileW
    {
        [PreserveSig] int GetClassID(out Guid classId);
        [PreserveSig] int IsDirty();
        [PreserveSig] int Load([MarshalAs(UnmanagedType.LPWStr)] string fileName, uint mode);
        [PreserveSig] int Save([MarshalAs(UnmanagedType.LPWStr)] string fileName, [MarshalAs(UnmanagedType.Bool)] bool remember);
        [PreserveSig] int SaveCompleted([MarshalAs(UnmanagedType.LPWStr)] string fileName);
        [PreserveSig] int GetCurFile(out IntPtr fileName);
    }

    [ComImport, Guid("00021401-0000-0000-C000-000000000046"),
     ClassInterface(ClassInterfaceType.None)]
    public class ShellLinkComObject { }

    public sealed class NativeShellLinkInfo
    {
        public string Target { get; set; }
        public string Arguments { get; set; }
        public string WorkingDirectory { get; set; }
        public string Description { get; set; }
        public string IconPath { get; set; }
        public int IconIndex { get; set; }
        public short Hotkey { get; set; }
        public int WindowStyle { get; set; }
    }

    public static class NativeShellLinkApi
    {
        private const uint StgmRead = 0x00000000;
        private const uint StgmReadWrite = 0x00000002;
        private const int BufferSize = 32768;

        private static void Check(int hr, string operation, string path)
        {
            if (hr < 0)
            {
                var ex = Marshal.GetExceptionForHR(hr);
                throw new COMException(operation + " failed for '" + path + "': " +
                    (ex == null ? "Unknown COM error." : ex.Message), hr);
            }
        }

        private static NativeShellLinkInfo ReadFrom(IShellLinkW link, string path)
        {
            var target = new StringBuilder(BufferSize);
            var args = new StringBuilder(BufferSize);
            var working = new StringBuilder(BufferSize);
            var description = new StringBuilder(BufferSize);
            var icon = new StringBuilder(BufferSize);
            short hotkey;
            int showCommand;
            int iconIndex;

            Check(link.GetPath(target, target.Capacity, IntPtr.Zero, 0), "IShellLinkW.GetPath", path);
            Check(link.GetArguments(args, args.Capacity), "IShellLinkW.GetArguments", path);
            Check(link.GetWorkingDirectory(working, working.Capacity), "IShellLinkW.GetWorkingDirectory", path);
            Check(link.GetDescription(description, description.Capacity), "IShellLinkW.GetDescription", path);
            Check(link.GetHotkey(out hotkey), "IShellLinkW.GetHotkey", path);
            Check(link.GetShowCmd(out showCommand), "IShellLinkW.GetShowCmd", path);
            Check(link.GetIconLocation(icon, icon.Capacity, out iconIndex), "IShellLinkW.GetIconLocation", path);

            return new NativeShellLinkInfo {
                Target = target.ToString(),
                Arguments = args.ToString(),
                WorkingDirectory = working.ToString(),
                Description = description.ToString(),
                IconPath = icon.ToString(),
                IconIndex = iconIndex,
                Hotkey = hotkey,
                WindowStyle = showCommand
            };
        }

        public static NativeShellLinkInfo Read(string path)
        {
            object rcw = null;
            try
            {
                rcw = new ShellLinkComObject();
                var link = (IShellLinkW)rcw;
                var persist = (IPersistFileW)rcw;
                Check(persist.Load(path, StgmRead), "IPersistFile.Load", path);
                return ReadFrom(link, path);
            }
            finally
            {
                if (rcw != null && Marshal.IsComObject(rcw))
                    Marshal.FinalReleaseComObject(rcw);
            }
        }

        public static NativeShellLinkInfo SetIcon(string path, string iconPath, int iconIndex)
        {
            object rcw = null;
            NativeShellLinkInfo before;
            try
            {
                rcw = new ShellLinkComObject();
                var link = (IShellLinkW)rcw;
                var persist = (IPersistFileW)rcw;
                Check(persist.Load(path, StgmReadWrite), "IPersistFile.Load(STGM_READWRITE)", path);
                before = ReadFrom(link, path);
                Check(link.SetIconLocation(iconPath ?? String.Empty, iconIndex), "IShellLinkW.SetIconLocation", path);
                Check(persist.Save(path, true), "IPersistFile.Save", path);
            }
            finally
            {
                if (rcw != null && Marshal.IsComObject(rcw))
                    Marshal.FinalReleaseComObject(rcw);
            }

            // Re-open from disk in a fresh Shell Link object. Do not trust the
            // first COM object's in-memory state as proof that the file saved.
            var after = Read(path);
            if (!String.Equals(before.Target, after.Target, StringComparison.Ordinal) ||
                !String.Equals(before.Arguments, after.Arguments, StringComparison.Ordinal) ||
                !String.Equals(before.WorkingDirectory, after.WorkingDirectory, StringComparison.Ordinal) ||
                !String.Equals(before.Description, after.Description, StringComparison.Ordinal) ||
                before.Hotkey != after.Hotkey || before.WindowStyle != after.WindowStyle)
                throw new InvalidOperationException("Shortcut launch metadata changed while updating its icon: " + path);

            if (!String.Equals(after.IconPath, iconPath ?? String.Empty, StringComparison.OrdinalIgnoreCase) ||
                after.IconIndex != iconIndex)
                throw new InvalidOperationException("Windows did not persist the requested icon path/index. Actual='" +
                    after.IconPath + "', index=" + after.IconIndex + "; expected='" + (iconPath ?? String.Empty) + "', index=" + iconIndex + ".");

            return after;
        }
        public static NativeShellLinkInfo Create(string shortcutPath, string target,
            string arguments, string workingDirectory, string iconPath, int iconIndex,
            string description, short hotkey, int windowStyle)
        {
            object rcw = null;
            try
            {
                if (System.IO.File.Exists(shortcutPath))
                    throw new InvalidOperationException("Refusing to overwrite an existing shortcut: " + shortcutPath);

                rcw = new ShellLinkComObject();
                var link = (IShellLinkW)rcw;
                var persist = (IPersistFileW)rcw;
                Check(link.SetPath(target), "IShellLinkW.SetPath", shortcutPath);
                Check(link.SetArguments(arguments ?? String.Empty), "IShellLinkW.SetArguments", shortcutPath);
                Check(link.SetWorkingDirectory(workingDirectory ?? String.Empty), "IShellLinkW.SetWorkingDirectory", shortcutPath);
                Check(link.SetDescription(description ?? String.Empty), "IShellLinkW.SetDescription", shortcutPath);
                Check(link.SetHotkey(hotkey), "IShellLinkW.SetHotkey", shortcutPath);
                Check(link.SetShowCmd(windowStyle), "IShellLinkW.SetShowCmd", shortcutPath);
                Check(link.SetIconLocation(iconPath, iconIndex), "IShellLinkW.SetIconLocation", shortcutPath);
                Check(persist.Save(shortcutPath, true), "IPersistFile.Save(new link)", shortcutPath);
            }
            finally
            {
                if (rcw != null && Marshal.IsComObject(rcw))
                    Marshal.FinalReleaseComObject(rcw);
            }
            return Read(shortcutPath);
        }
    }
}
'@
    Add-Type -TypeDefinition $nativeSource -Language CSharp -ErrorAction Stop
}

function Get-NativeShellLinkInfo {
    param([Parameter(Mandatory)][string]$Path)
    return [GIS.NativeShellLinkApi]::Read([System.IO.Path]::GetFullPath($Path))
}

function Set-NativeShellLinkIcon {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$IconPath,[int]$IconIndex = 0)
    $fullIconPath = if ([string]::IsNullOrWhiteSpace($IconPath)) { '' } else { [System.IO.Path]::GetFullPath($IconPath) }
    return [GIS.NativeShellLinkApi]::SetIcon(
        [System.IO.Path]::GetFullPath($Path),
        $fullIconPath,
        $IconIndex
    )
}

function New-NativeShellLink {
    param(
        [Parameter(Mandatory)][string]$ShortcutPath,
        [Parameter(Mandatory)][string]$Target,
        [string]$Arguments = '',
        [string]$WorkingDirectory = '',
        [Parameter(Mandatory)][string]$IconPath,
        [int]$IconIndex = 0,
        [string]$Description = '',
        [System.Int16]$Hotkey = 0,
        [int]$WindowStyle = 1
    )
    return [GIS.NativeShellLinkApi]::Create(
        [System.IO.Path]::GetFullPath($ShortcutPath),
        $Target,
        $Arguments,
        $WorkingDirectory,
        [System.IO.Path]::GetFullPath($IconPath),
        $IconIndex,
        $Description,
        $Hotkey,
        $WindowStyle
    )
}

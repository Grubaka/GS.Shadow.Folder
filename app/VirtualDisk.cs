using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace SecretFolders
{
    public static class VirtualDisk
    {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int SetCurrentProcessExplicitAppUserModelID(string appId);

        public static void SetDesktopIdentity()
        {
            Marshal.ThrowExceptionForHR(SetCurrentProcessExplicitAppUserModelID("GrubakaStudio.GS.SHADOW"));
        }

        private const uint AttachReadWrite = 0x00020000;
        private const uint DetachAccess = 0x00040000;
        private const uint GetInfo = 0x00080000;
        private const uint NoDriveLetter = 2;
        private static readonly Guid MicrosoftVendor = new Guid("EC984AEC-A0F9-47E9-901F-71415A66345B");

        [StructLayout(LayoutKind.Sequential)]
        private struct StorageType
        {
            public uint DeviceId;
            public Guid VendorId;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CreateVersion2
        {
            public Guid UniqueId;
            public ulong MaximumSize;
            public uint BlockSize;
            public uint SectorSize;
            public uint PhysicalSectorSize;
            public IntPtr ParentPath;
            public IntPtr SourcePath;
            public uint OpenFlags;
            public StorageType ParentType;
            public StorageType SourceType;
            public Guid ResiliencyGuid;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct CreateParameters
        {
            public uint Version;
            public CreateVersion2 Values;
        }

        [DllImport("virtdisk.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint CreateVirtualDisk(ref StorageType storageType, string path, uint access,
            IntPtr security, uint flags, uint providerFlags, ref CreateParameters parameters,
            IntPtr overlapped, out SafeFileHandle handle);

        [DllImport("virtdisk.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint OpenVirtualDisk(ref StorageType storageType, string path, uint access,
            uint flags, IntPtr parameters, out SafeFileHandle handle);

        [DllImport("virtdisk.dll", ExactSpelling = true)]
        private static extern uint AttachVirtualDisk(SafeFileHandle handle, IntPtr security, uint flags,
            uint providerFlags, IntPtr parameters, IntPtr overlapped);

        [DllImport("virtdisk.dll", ExactSpelling = true)]
        private static extern uint DetachVirtualDisk(SafeFileHandle handle, uint flags, uint providerFlags);

        [DllImport("virtdisk.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern uint GetVirtualDiskPhysicalPath(SafeFileHandle handle,
            ref uint pathSizeInBytes, StringBuilder path);

        private static StorageType Vhdx()
        {
            return new StorageType { DeviceId = 3, VendorId = MicrosoftVendor };
        }

        private static void Check(uint status, string operation)
        {
            if (status != 0)
            {
                var error = new Win32Exception((int)status);
                throw new Win32Exception((int)status, operation + " (" + status + "): " + error.Message);
            }
        }

        public static void Create(string path, ulong size)
        {
            var type = Vhdx();
            var parameters = new CreateParameters
            {
                Version = 2,
                Values = new CreateVersion2 { MaximumSize = size, SectorSize = 512, PhysicalSectorSize = 4096 }
            };
            SafeFileHandle handle;
            Check(CreateVirtualDisk(ref type, path, 0, IntPtr.Zero, 0, 0, ref parameters, IntPtr.Zero,
                out handle), "CreateVirtualDisk");
            handle.Dispose();
        }

        public static SafeFileHandle Attach(string path)
        {
            var type = Vhdx();
            SafeFileHandle handle;
            Check(OpenVirtualDisk(ref type, path, AttachReadWrite | DetachAccess | GetInfo, 0, IntPtr.Zero,
                out handle), "OpenVirtualDisk");
            try
            {
                // Keep the attachment tied to this handle, including on process exit.
                Check(AttachVirtualDisk(handle, IntPtr.Zero, NoDriveLetter, 0, IntPtr.Zero, IntPtr.Zero),
                    "AttachVirtualDisk");
                return handle;
            }
            catch
            {
                handle.Dispose();
                throw;
            }
        }

        public static string PhysicalPath(SafeFileHandle handle)
        {
            var path = new StringBuilder(260);
            uint bytes = (uint)path.Capacity * 2;
            Check(GetVirtualDiskPhysicalPath(handle, ref bytes, path), "GetVirtualDiskPhysicalPath");
            return path.ToString();
        }

        public static void Detach(SafeFileHandle handle)
        {
            Check(DetachVirtualDisk(handle, 0, 0), "DetachVirtualDisk");
            handle.Dispose();
        }
    }
}

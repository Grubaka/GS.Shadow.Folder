using System;
using System.IO;
using System.Security;
using System.Security.Cryptography;
using System.Runtime.InteropServices;
using System.Text;

namespace SecretFolders
{
    public static class ProfileCrypto
    {
        public static byte[] Salt()
        {
            var bytes = new byte[16];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(bytes);
            return bytes;
        }

        public static byte[] Derive(SecureString password, byte[] salt)
        {
            if (salt.Length != 16) throw new CryptographicException("Invalid profile salt.");
            var ptr = Marshal.SecureStringToBSTR(password);
            var bytes = new byte[password.Length * 2];
            try
            {
                Marshal.Copy(ptr, bytes, 0, bytes.Length);
                using (var kdf = new Rfc2898DeriveBytes(bytes, salt, 600000, HashAlgorithmName.SHA256))
                    return kdf.GetBytes(64);
            }
            finally
            {
                Array.Clear(bytes, 0, bytes.Length);
                Marshal.ZeroFreeBSTR(ptr);
            }
        }

        private static byte[] Tag(byte[] key, string purpose, byte[] data, int length)
        {
            var macKey = new byte[32];
            Buffer.BlockCopy(key, 32, macKey, 0, macKey.Length);
            try
            {
                using (var mac = new HMACSHA256(macKey))
                {
                    var domain = Encoding.UTF8.GetBytes(purpose + "\0");
                    mac.TransformBlock(domain, 0, domain.Length, domain, 0);
                    mac.TransformFinalBlock(data, 0, length);
                    return mac.Hash;
                }
            }
            finally { Array.Clear(macKey, 0, macKey.Length); }
        }

        private static Aes Cipher(byte[] key)
        {
            var cipher = Aes.Create();
            var encryptionKey = new byte[32];
            Buffer.BlockCopy(key, 0, encryptionKey, 0, encryptionKey.Length);
            try { cipher.Key = encryptionKey; }
            finally { Array.Clear(encryptionKey, 0, encryptionKey.Length); }
            cipher.Mode = CipherMode.CBC;
            cipher.Padding = PaddingMode.PKCS7;
            return cipher;
        }

        public static string Seal(byte[] key, string purpose, string text)
        {
            var plain = Encoding.UTF8.GetBytes(text);
            try
            {
                using (var aes = Cipher(key))
                using (var encryptor = aes.CreateEncryptor())
                {
                    var encrypted = encryptor.TransformFinalBlock(plain, 0, plain.Length);
                    var envelope = new byte[16 + encrypted.Length + 32];
                    Buffer.BlockCopy(aes.IV, 0, envelope, 0, 16);
                    Buffer.BlockCopy(encrypted, 0, envelope, 16, encrypted.Length);
                    var tag = Tag(key, purpose, envelope, envelope.Length - 32);
                    Buffer.BlockCopy(tag, 0, envelope, envelope.Length - 32, 32);
                    return Convert.ToBase64String(envelope);
                }
            }
            finally { Array.Clear(plain, 0, plain.Length); }
        }

        public static string Open(byte[] key, string purpose, string text)
        {
            var envelope = Convert.FromBase64String(text);
            if (envelope.Length < 64 || envelope.Length % 16 != 0)
                throw new CryptographicException("Invalid encrypted record.");
            var offset = envelope.Length - 32;
            var expected = Tag(key, purpose, envelope, offset);
            int difference = 0;
            for (int i = 0; i < expected.Length; i++) difference |= expected[i] ^ envelope[offset + i];
            if (difference != 0) throw new CryptographicException("Invalid password or encrypted record.");
            using (var aes = Cipher(key))
            {
                var iv = new byte[16];
                Buffer.BlockCopy(envelope, 0, iv, 0, iv.Length);
                aes.IV = iv;
                using (var decryptor = aes.CreateDecryptor())
                {
                    var plain = decryptor.TransformFinalBlock(envelope, 16, offset - 16);
                    try { return Encoding.UTF8.GetString(plain); }
                    finally { Array.Clear(plain, 0, plain.Length); }
                }
            }
        }
    }
}

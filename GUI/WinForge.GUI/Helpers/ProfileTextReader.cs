/*
 * Copyright 2026 Julien Bombled
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

using System.IO;
using System.Text;

namespace WinForge.GUI.Helpers;

/// <summary>
/// Reads the text of a profile file the way the engine does: strict UTF-8, then the ANSI
/// code page of Windows when the bytes are not valid UTF-8. Every other error goes to the caller.
/// </summary>
internal static class ProfileTextReader
{
    private const int SystemAnsiCodePage = 0;

    private static readonly UTF8Encoding StrictUtf8 = new(false, throwOnInvalidBytes: true);

    /// <summary>
    /// The ANSI encoding of Windows. Encoding.GetEncoding(0) is UTF-8 unless the provider is
    /// registered for the whole application, so the provider is asked directly.
    /// </summary>
    private static Encoding? AnsiEncoding => CodePagesEncodingProvider.Instance.GetEncoding(SystemAnsiCodePage);

    /// <summary>Reads a profile file.</summary>
    public static string Read(string path)
    {
        try
        {
            return File.ReadAllText(path, StrictUtf8);
        }
        catch (DecoderFallbackException)
        {
            Encoding? ansi = AnsiEncoding;
            return ansi is null ? File.ReadAllText(path) : File.ReadAllText(path, ansi);
        }
    }

    /// <summary>Reads a profile file without blocking the caller.</summary>
    public static async Task<string> ReadAsync(string path)
    {
        try
        {
            return await File.ReadAllTextAsync(path, StrictUtf8);
        }
        catch (DecoderFallbackException)
        {
            Encoding? ansi = AnsiEncoding;
            return ansi is null ? await File.ReadAllTextAsync(path) : await File.ReadAllTextAsync(path, ansi);
        }
    }
}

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

using System.Text.Json;
using System.Text.Json.Serialization;

namespace WinForge.GUI.Services;

/// <summary>
/// Reads the ignored updates from a file that may hold anything: entries whose value is a
/// text are kept, the rest is dropped, and none of it costs the other settings.
/// </summary>
internal sealed class IgnoredUpdatesJsonConverter : JsonConverter<Dictionary<string, string>>
{
    public override Dictionary<string, string> Read(
        ref Utf8JsonReader reader,
        Type typeToConvert,
        JsonSerializerOptions options)
    {
        Dictionary<string, string> entries = [];
        if (reader.TokenType != JsonTokenType.StartObject)
        {
            reader.Skip();
            return entries;
        }

        while (reader.Read() && reader.TokenType == JsonTokenType.PropertyName)
        {
            string id = reader.GetString()!;
            reader.Read();
            if (reader.TokenType == JsonTokenType.String)
            {
                entries[id] = reader.GetString()!;
            }
            else
            {
                reader.Skip();
            }
        }

        return entries;
    }

    public override void Write(Utf8JsonWriter writer, Dictionary<string, string> value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        foreach ((string id, string version) in value)
        {
            writer.WriteString(id, version);
        }

        writer.WriteEndObject();
    }
}

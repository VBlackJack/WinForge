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

using System;
using WinForge.GUI.Services.Implementations;
using Xunit;

namespace WinForge.GUI.Tests;

[Collection("ChocolateyRoot")]
public class EnvironmentValueSelectionTests
{
    [Theory]
    [InlineData("ChocolateyInstall", "machine", "user", "machine")]
    [InlineData("ChocolateyInstall", null, "user", null)]
    [InlineData("JAVA_HOME", "machine", "user", "user")]
    [InlineData("JAVA_HOME", "machine", null, "machine")]
    public void SelectEnvironmentValue_NeverTakesChocolateyInstallFromTheUser(
        string name, string? machine, string? user, string? expected)
    {
        Assert.Equal(expected, PrerequisitesServiceImpl.SelectEnvironmentValue(name, machine, user));
    }

    [Theory]
    [InlineData("machine", "machine")]
    [InlineData(null, null)]
    public void ApplyEnvironmentValue_DropsAnInheritedChocolateyInstall(string? machine, string? expected)
    {
        string? saved = Environment.GetEnvironmentVariable("ChocolateyInstall");
        try
        {
            Environment.SetEnvironmentVariable("ChocolateyInstall", "inherited");

            PrerequisitesServiceImpl.ApplyEnvironmentValue("ChocolateyInstall", machine, "user");

            Assert.Equal(expected, Environment.GetEnvironmentVariable("ChocolateyInstall"));
        }
        finally
        {
            Environment.SetEnvironmentVariable("ChocolateyInstall", saved);
        }
    }
}

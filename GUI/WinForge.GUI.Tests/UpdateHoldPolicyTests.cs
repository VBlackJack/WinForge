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

using WinForge.GUI.Models;
using WinForge.GUI.Services;

namespace WinForge.GUI.Tests;

public class UpdateHoldPolicyTests
{
    [Theory]
    // Every version
    [InlineData("*", "2.0", "1.0", UpdateHoldReason.IgnoredAllVersions)]
    [InlineData("*", "", "", UpdateHoldReason.IgnoredAllVersions)]
    [InlineData("*", "9.0", "8.0", UpdateHoldReason.IgnoredAllVersions)]
    // The ignored version and older ones are held, a newer one is offered
    [InlineData("2.0", "2.0", "1.0", UpdateHoldReason.IgnoredVersion)]
    [InlineData("2.0", "1.5", "1.0", UpdateHoldReason.IgnoredVersion)]
    [InlineData("2.0", "2.0.1", "1.0", UpdateHoldReason.None)]
    [InlineData("2.0", "10.0", "1.0", UpdateHoldReason.None)]
    // Reached by the installed version: the entry says nothing any more
    [InlineData("2.0", "2.0", "2.0", UpdateHoldReason.None)]
    [InlineData("2.0", "1.5", "3.0", UpdateHoldReason.None)]
    // Without versions, only the same text
    [InlineData("latest", "latest", "1.0", UpdateHoldReason.IgnoredVersion)]
    [InlineData("latest", "newest", "1.0", UpdateHoldReason.None)]
    [InlineData("latest", "Latest", "1.0", UpdateHoldReason.None)]
    [InlineData("latest", "2.0", "1.0", UpdateHoldReason.None)]
    [InlineData("2.0", "latest", "1.0", UpdateHoldReason.None)]
    [InlineData("2.0", "", "1.0", UpdateHoldReason.None)]
    [InlineData("latest", "latest", "latest", UpdateHoldReason.None)]
    public void Evaluate_ShouldFollowTheStoredChoice(
        string ignored, string offered, string installed, UpdateHoldReason expected)
    {
        Assert.Equal(expected, UpdateHoldPolicy.Evaluate(
            "App.One", offered, installed, new IgnoredUpdate("App.One", ignored)));
    }

    [Fact]
    public void Evaluate_ShouldCompareTheIdentifierWithoutCaseAndRefuseAnotherOne()
    {
        IgnoredUpdate entry = new("app.one", UpdateHoldPolicy.AllVersions);

        Assert.Equal(UpdateHoldReason.IgnoredAllVersions, UpdateHoldPolicy.Evaluate("App.One", "2.0", "1.0", entry));
        Assert.Equal(UpdateHoldReason.None, UpdateHoldPolicy.Evaluate("App.Two", "2.0", "1.0", entry));
        Assert.Equal(UpdateHoldReason.None, UpdateHoldPolicy.Evaluate("App.One", "2.0", "1.0", entry: null));
    }

    [Theory]
    [InlineData("*", "99.0", false)]
    [InlineData("2.0", "1.9", false)]
    [InlineData("2.0", "2.0", true)]
    [InlineData("2.0", "2.1", true)]
    [InlineData("2.0", "", false)]
    [InlineData("2.0", "Installed", false)]
    public void IsReached_ShouldTellWhenTheEntryIsUseless(string ignored, string installed, bool expected)
    {
        Assert.Equal(expected, UpdateHoldPolicy.IsReached(new IgnoredUpdate("App.One", ignored), installed));
    }
}

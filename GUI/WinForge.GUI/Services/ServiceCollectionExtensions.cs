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
using Microsoft.Extensions.DependencyInjection;
using WinForge.GUI.Configuration;
using WinForge.GUI.Services.Coordinators;
using WinForge.GUI.Services.Implementations;
using WinForge.GUI.Services.PowerShell;
using WinForge.GUI.Services.ReleaseAges;
using WinForge.GUI.Services.Resume;
using WinForge.GUI.ViewModels;

namespace WinForge.GUI.Services;

/// <summary>
/// Extension methods for configuring dependency injection.
/// </summary>
public static class ServiceCollectionExtensions
{
    /// <summary>
    /// Adds WinForge services to the service collection.
    /// </summary>
    public static IServiceCollection AddWinForgeServices(this IServiceCollection services)
    {
        // Register PowerShell support services (ISP compliant, specialized services)
        services.AddSingleton<IRepositoryPathService, RepositoryPathService>();

        // Register logging service
        services.AddSingleton<IFileLogWriter>((IServiceProvider serviceProvider) => new FileLogWriter(
            serviceProvider.GetRequiredService<IRepositoryPathService>().LogsDirectory));
        services.AddSingleton<ILoggerFactory>((IServiceProvider serviceProvider) => new LoggerFactory(
            serviceProvider.GetRequiredService<IFileLogWriter>()));
        services.AddSingleton<ILoggingService>((IServiceProvider serviceProvider) => new LoggingService(
            serviceProvider.GetRequiredService<IFileLogWriter>()));

        // The only way the application learns which Chocolatey it may run
        services.AddSingleton<IChocolateyProgramService, ChocolateyProgramService>();

        // Register detection service (used by application management)
        services.AddSingleton<IDetectionProbe, DetectionProbe>();
        services.AddSingleton<RegistryDetectionService>();
        services.AddSingleton<JsonApplicationDetectionService>();
        services.AddSingleton<IApplicationDetectionService, HybridDetectionService>();
        services.AddSingleton<CacheWarmingService>();

        services.AddSingleton<IPowerShellExecutionService, PowerShellExecutionService>();
        services.AddSingleton<IApplicationCacheService, ApplicationCacheService>();
        services.AddSingleton<IProfileMigrationService, ProfileMigrationService>();

        // Register focused service implementations (ISP compliant)
        services.AddSingleton<IVersionService, VersionServiceImpl>();
        services.AddSingleton<ISystemInfoService, SystemInfoServiceImpl>();
        services.AddSingleton<IProfileManagementService, ProfileManagementServiceImpl>();
        services.AddSingleton<IApplicationLauncher, ApplicationLauncher>();
        services.AddSingleton<IApplicationManagementService, ApplicationManagementServiceImpl>();
        services.AddSingleton<IPrerequisitesService, PrerequisitesServiceImpl>();

        // Register PowerShellBridge facade for backward compatibility
        // Components that still depend on IPowerShellBridge can use the facade
        // New components should depend on the focused interfaces directly
        services.AddSingleton<IPowerShellBridge, PowerShellBridgeFacade>();

        // Register other application services
        services.AddSingleton<IDeploymentHistoryService, DeploymentHistoryService>();
        services.AddSingleton<IAppSettingsService, AppSettingsService>();
        services.AddSingleton<IThemeService, ThemeService>();
        services.AddSingleton<IProfileExportService, ProfileExportService>();
        services.AddSingleton<IDeploymentStateService, DeploymentStateService>();
        services.AddSingleton<IScheduledDeploymentService, ScheduledDeploymentService>();
        services.AddSingleton<IUndoService, UndoService>();
        services.AddSingleton<IValidationService, ValidationService>();
        services.AddSingleton<IProfileValidationService, ProfileValidationService>();
        services.AddSingleton<IProfileBridge, ProfileBridge>();
        services.AddSingleton<IApplicationBridge, ApplicationBridge>();
        services.AddSingleton<IApplicationDatabaseService, ApplicationDatabaseService>();
        services.AddSingleton<CatalogRefresher>();
        services.AddSingleton<IPackageVerificationService, PackageVerificationService>();
        services.AddSingleton<IPackageSearchService, PackageSearchService>();
        services.AddSingleton<ToastService>();
        services.AddSingleton<IToastService>(sp => sp.GetRequiredService<ToastService>());
        services.AddSingleton<IErrorHistoryService, ErrorHistoryService>();
        services.AddSingleton<INavigationService, NavigationService>();
        services.AddSingleton<IDialogService, DialogService>();
        services.AddSingleton<IFileDialogService, FileDialogService>();
        services.AddSingleton<IApplicationEditorDialogService, ApplicationEditorDialogService>();
        services.AddSingleton<IApplicationLifetimeService, ApplicationLifetimeService>();
        services.AddSingleton<IProcessLauncher, ProcessLauncher>();
        services.AddSingleton<IDesktopOpener, DesktopOpener>();
        services.AddSingleton<IClipboardService, ClipboardService>();
        services.AddSingleton<IPauseGate, PauseGate>();
        services.AddSingleton<IUpdateScanStateService, UpdateScanStateService>();
        services.AddSingleton((IServiceProvider serviceProvider) => CreateReleaseAgeCheck(serviceProvider));
        services.AddSingleton<IgnoredUpdateStore>();
        services.AddSingleton<IBatchResumeService, BatchResumeService>();
        services.AddSingleton<IAppScanCoordinator, AppScanCoordinator>();
        services.AddSingleton<IAppInstallationCoordinator, AppInstallationCoordinator>();
        services.AddSingleton<IAppUpdateCoordinator, AppUpdateCoordinator>();
        services.AddSingleton<IAppUninstallCoordinator, AppUninstallCoordinator>();

        // Register shell ViewModel as singleton (owns MainWindow shell state)
        services.AddSingleton<MainWindowViewModel>();

        // Register ViewModels as transient (new instance per request)
        services.AddTransient<DashboardViewModel>();
        services.AddTransient<DeploymentViewModel>();
        services.AddSingleton<OperationGate>();
        services.AddTransient<AppsViewModel>();
        services.AddTransient<AppCatalogViewModel>();
        services.AddTransient<LogsViewModel>();
        services.AddTransient<ApplicationEditorViewModel>();
        services.AddTransient<SettingsViewModel>();
        services.AddTransient<PrerequisitesViewModel>();

        return services;
    }

    // The ages live beside the settings, in the data folder of the user
    private static ReleaseAgeCheck CreateReleaseAgeCheck(IServiceProvider serviceProvider)
    {
        string settingsPath = serviceProvider.GetRequiredService<IRepositoryPathService>().SettingsFilePath;
        ILoggerFactory loggerFactory = serviceProvider.GetRequiredService<ILoggerFactory>();
        ReleaseAgeStore ages = new ReleaseAgeStore(
            Path.Join(Path.GetDirectoryName(settingsPath), WinForgePathNames.ReleaseAgesFileName),
            loggerFactory: loggerFactory);

        return new ReleaseAgeCheck(ages, new WingetReleaseDateSource(), loggerFactory);
    }
}

using System.Windows;

namespace MDGsm.Desktop;

public partial class App : Application
{
    protected override async void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        var startupRoute = O46OwnerBootstrapStartup.ClassifyStartup();
        if (startupRoute == O46StartupRoute.Wizard)
        {
            var wizard = new O46OwnerBootstrapWizardWindow();
            wizard.SetupCompleted += async (_, _) => await ShowLoginFlowAsync(wizard);
            MainWindow = wizard;
            wizard.Show();
            return;
        }

        if (startupRoute == O46StartupRoute.Blocked)
        {
            MessageBox.Show(
                O46OwnerBootstrapStartup.GetStartupBlockedStatusText(),
                "MD-Gsm — وضعیت راه‌اندازی",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
            Shutdown();
            return;
        }

        await ShowLoginFlowAsync(null);
    }

    private async Task ShowLoginFlowAsync(Window? completedWizard)
    {
        // Keep the process alive while replacing the completed Wizard with Login,
        // then with the authenticated Dashboard. A cancelled Login exits; the
        // next launch still routes to Login because Completed is terminal.
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        completedWizard?.Hide();

        var loginWindow = new LoginWindow();
        MainWindow = loginWindow;
        var loginResult = loginWindow.ShowDialog();
        var session = loginWindow.TakeSession();

        if (loginResult != true || session is null || !session.IsUsable)
        {
            if (session is not null)
                await session.CloseAsync();
            completedWizard?.Close();
            Shutdown();
            return;
        }

        try
        {
            var dashboard = new MainWindow(session);
            MainWindow = dashboard;
            ShutdownMode = ShutdownMode.OnMainWindowClose;
            dashboard.Show();
            completedWizard?.Close();
        }
        catch (Exception)
        {
            await session.CloseAsync();
            completedWizard?.Close();
            MessageBox.Show(
                "ساخت داشبورد با نشست احرازشده ممکن نشد. نشست بسته شد؛ برنامه را دوباره اجرا کنید.",
                "MD-Gsm",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
            Shutdown();
        }
    }
}

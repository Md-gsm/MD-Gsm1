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

        // Do not allow WPF's last-window behavior to shut down between the modal Login
        // dialog and the authenticated Dashboard window.
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        var loginWindow = new LoginWindow();
        MainWindow = loginWindow;
        var loginResult = loginWindow.ShowDialog();
        var session = loginWindow.TakeSession();

        if (loginResult != true || session is null || !session.IsUsable)
        {
            if (session is not null)
                await session.CloseAsync();
            Shutdown();
            return;
        }

        try
        {
            var dashboard = new MainWindow(session);
            MainWindow = dashboard;
            ShutdownMode = ShutdownMode.OnMainWindowClose;
            dashboard.Show();
        }
        catch (Exception)
        {
            await session.CloseAsync();
            MessageBox.Show(
                "ساخت داشبورد با نشست احرازشده ممکن نشد. نشست بسته شد؛ برنامه را دوباره اجرا کنید.",
                "MD-Gsm",
                MessageBoxButton.OK,
                MessageBoxImage.Error);
            Shutdown();
        }
    }
}

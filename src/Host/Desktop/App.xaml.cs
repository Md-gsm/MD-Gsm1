using System.Diagnostics;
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
        // The API host queues its SYSTEM network re-evaluation task after the
        // durable Completed receipt is committed. That task can replace the
        // listener endpoint and restart Kestrel. Do not construct Login with
        // an endpoint sampled before that reconciliation has settled.
        ShutdownMode = ShutdownMode.OnExplicitShutdown;
        DesktopApiConnection readyConnection;
        try
        {
            readyConnection = await DesktopApiConnection.CreateStableReadyConnectionAsync(
                TimeSpan.FromSeconds(60),
                requiredConsecutiveSuccesses: 6);
        }
        catch (InvalidOperationException exception)
        {
            Trace.TraceWarning(
                "Secure API readiness did not stabilize before Login. FailureType={0}.",
                exception.GetType().Name);
            var message = completedWizard is not null
                ? "راه‌اندازی در پایگاه داده تکمیل و غیرقابل بازگشت ثبت شده است، اما اتصال امن API پس از تنظیم شبکه هنوز پایدار نشده است. وضعیت سرویس را بررسی و برنامه را دوباره اجرا کنید؛ ویزارد دوباره نمایش داده نخواهد شد."
                : "اتصال امن به API و پایگاه داده هنوز پایدار نیست. وضعیت سرویس را بررسی و پس از بازیابی دوباره برنامه را اجرا کنید.";
            MessageBox.Show(
                message,
                "MD-Gsm",
                MessageBoxButton.OK,
                MessageBoxImage.Warning);
            completedWizard?.Close();
            Shutdown();
            return;
        }

        completedWizard?.Hide();
        var loginWindow = new LoginWindow();
        loginWindow.ReplaceConnection(readyConnection);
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

        if (!session.HasPermission("dashboard.read"))
        {
            await session.CloseAsync();
            completedWizard?.Close();
            MessageBox.Show(
                "حساب شما مجوز ورود به داشبورد را ندارد. مدیر سیستم باید دسترسی dashboard.read را برای این حساب فعال کند.",
                "MD-Gsm — دسترسی ناکافی",
                MessageBoxButton.OK,
                MessageBoxImage.Warning);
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

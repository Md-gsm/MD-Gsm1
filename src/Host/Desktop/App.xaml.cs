using System.Windows;

namespace MDGsm.Desktop;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);

        if (O46OwnerBootstrapStartup.IsWizardModeEnabled())
        {
            var wizard = new O46OwnerBootstrapWizardWindow();
            MainWindow = wizard;
            wizard.Show();
            return;
        }

        var dashboard = new MainWindow();
        MainWindow = dashboard;
        dashboard.Show();
    }
}

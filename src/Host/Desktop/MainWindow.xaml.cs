using System.Collections.ObjectModel;
using System.ComponentModel;
using System.Globalization;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace MDGsm.Desktop;

public partial class MainWindow : Window
{
    private readonly DispatcherTimer _menuCloseTimer;
    private readonly DispatcherTimer _clockTimer;
    private readonly AuthenticatedIdentityAccessSession _authenticatedSession;
    private MenuRoot? _activeMenu;
    private Button? _activeMenuAnchor;
    private Popup? _activeGroupPopup;
    private readonly List<ReceptionRow> _allReceptionRows = [];
    private bool _receptionDataLoaded = false;

    private static readonly SolidColorBrush UrgentMarkerBrush = CreateFrozenBrush("#E00000");
    private static readonly SolidColorBrush PartnerMarkerBrush = CreateFrozenBrush("#8B5CF6");
    private static readonly SolidColorBrush LaterDeliveryMarkerBrush = CreateFrozenBrush("#10B981");
    private static readonly SolidColorBrush TodayDeliveryMarkerBrush = CreateFrozenBrush("#F97316");
    private static readonly SolidColorBrush DefaultMarkerBrush = CreateFrozenBrush("#94A3B8");
    private string _activeReceptionFilter = "deliveryToday";

    public ObservableCollection<MenuRoot> MainMenus { get; } = [];
    public ObservableCollection<ReceptionRow> ReceptionRows { get; } = [];
    public ObservableCollection<StatisticBarRow> PartStatistics { get; } = [];
    public ObservableCollection<StatisticBarRow> RepairStatistics { get; } = [];

    internal MainWindow(AuthenticatedIdentityAccessSession session)
    {
        ArgumentNullException.ThrowIfNull(session);
        if (!session.IsUsable || !session.HasPermission("dashboard.read"))
            throw new InvalidOperationException("A live IdentityAccess session with dashboard.read is required.");

        _authenticatedSession = session;
        InitializeComponent();
        OwnerAccessButton.Visibility = session.IsProductOwner ? Visibility.Visible : Visibility.Collapsed;
        DataContext = this;
        InitializePersonsWorkspace(session);

        var catalog = LoadMenuCatalog();
        if (catalog.MainMenus.Count != 11)
            throw new InvalidDataException($"کاتالوگ مرجع باید ۱۱ منوی اصلی داشته باشد؛ تعداد فعلی {catalog.MainMenus.Count} است.");

        foreach (var menu in FilterCatalogByPermissions(catalog, session.PermissionKeys))
            MainMenus.Add(menu);

        foreach (var button in QuickActionsBlock.Children.OfType<Button>())
        {
            if (button.Tag is string tag && tag is "QCK-01" or "QCK-02")
                button.Visibility = session.HasPermission("repairs.create")
                    ? Visibility.Visible
                    : Visibility.Collapsed;
        }

        var noAccessibleMenus = MainMenus.Count == 0;
        RefreshReceptionRows();
        UpdatePersianClock();
        StatusText.Text = noAccessibleMenus
            ? "هیچ منوی عملیاتی با مجوزهای فعال این حساب قابل نمایش نیست."
            : session.IsProductOwner ? "مالک اصلی وارد شده است." : "نشست کاربری معتبر است.";
        DetailsText.Text = noAccessibleMenus
            ? "دسترسی‌های این نشست از سرور دریافت شده‌اند؛ مالک سیستم باید مجوزهای لازم را اختصاص دهد."
            : "داده‌های عملیاتی فقط پس از اتصال سرویس‌های مربوط نمایش داده می‌شوند؛ هیچ رکورد یا آماری به‌صورت نمونه ساخته نمی‌شود.";

        _menuCloseTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(180) };
        _menuCloseTimer.Tick += MenuCloseTimer_Tick;
        _clockTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(30) };
        _clockTimer.Tick += async (_, _) =>
        {
            UpdatePersianClock();
            if (!_authenticatedSession.IsUsable)
            {
                StatusText.Text = "نشست منقضی شده است؛ برنامه در حال خروج امن است.";
                Close();
                return;
            }

            var renewed = await _authenticatedSession.RefreshLeaseAsync();
            if (!renewed && !_authenticatedSession.IsUsable)
            {
                StatusText.Text = "نشست منقضی یا لغو شده است؛ برنامه در حال خروج امن است.";
                Close();
                return;
            }

            if (!renewed)
                StatusText.Text = "ارتباط با سرویس احراز هویت برقرار نیست؛ تمدید نشست دوباره تلاش می‌شود.";
            else if (StatusText.Text.StartsWith("ارتباط با سرویس احراز هویت", StringComparison.Ordinal))
                StatusText.Text = _authenticatedSession.IsProductOwner
                    ? "مالک اصلی وارد شده است."
                    : "نشست کاربری معتبر است.";
        };
        _clockTimer.Start();
    }

    private void OwnerAccessButton_Click(object sender, RoutedEventArgs e)
    {
        if (!_authenticatedSession.IsUsable || !_authenticatedSession.IsProductOwner)
        {
            StatusText.Text = "مدیریت کاربران فقط برای مالک اصلی مجاز است.";
            return;
        }

        var window = new OwnerAccessManagementWindow(_authenticatedSession)
        {
            Owner = this,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        window.ShowDialog();
    }

    private void MainWindow_Loaded(object sender, RoutedEventArgs e)
    {
        // Reassert maximize after WPF measures the startup window so the dashboard uses the current
        // monitor's work area on both laptop panels and external monitors.
        if (WindowState != WindowState.Maximized)
            WindowState = WindowState.Maximized;
        DashboardView.InvalidateMeasure();
        DashboardView.UpdateLayout();
        ApplyDashboardResponsiveLayout();
    }

    private static IReadOnlyList<MenuRoot> FilterCatalogByPermissions(
        MenuCatalogDocument catalog,
        IReadOnlySet<string> permissions)
    {
        ArgumentNullException.ThrowIfNull(catalog);
        ArgumentNullException.ThrowIfNull(permissions);

        var filtered = new List<MenuRoot>();
        foreach (var menu in catalog.MainMenus)
        {
            var groups = new List<MenuGroup>();
            foreach (var group in menu.Groups)
            {
                if (group.DisplayMode.Equals("hidden", StringComparison.OrdinalIgnoreCase))
                    continue;

                var allowedItems = group.Items
                    .Where(item => MenuPermissionMap.IsVisible(item.Id, permissions))
                    .ToList();
                if (allowedItems.Count == 0)
                    continue;

                groups.Add(new MenuGroup
                {
                    Title = group.Title,
                    DisplayMode = group.DisplayMode,
                    SeparatorBefore = group.SeparatorBefore,
                    Items = allowedItems
                });
            }

            if (groups.Count > 0)
            {
                filtered.Add(new MenuRoot
                {
                    Id = menu.Id,
                    Title = menu.Title,
                    Groups = groups
                });
            }
        }

        return filtered;
    }

    private static MenuCatalogDocument LoadMenuCatalog()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "Assets", "menu-catalog-fa.json");
        if (!File.Exists(path))
            throw new InvalidDataException("فایل کاتالوگ منو در پوشهٔ Assets پیدا نشد.");

        var options = new JsonSerializerOptions { PropertyNameCaseInsensitive = true };
        var catalog = JsonSerializer.Deserialize<MenuCatalogDocument>(File.ReadAllText(path), options)
            ?? throw new InvalidDataException("فایل کاتالوگ منو خالی یا نامعتبر است.");

        if (catalog.MainMenus.Count == 0 || catalog.MainMenus.Any(m => string.IsNullOrWhiteSpace(m.Id) || string.IsNullOrWhiteSpace(m.Title)))
            throw new InvalidDataException("کاتالوگ منو دارای منوی اصلی نامعتبر است.");
        if (catalog.MainMenus.Select(m => m.Id).Distinct(StringComparer.Ordinal).Count() != catalog.MainMenus.Count)
            throw new InvalidDataException("شناسهٔ منوهای اصلی باید یکتا باشد.");

        var invalidGroup = catalog.MainMenus.SelectMany(menu => menu.Groups)
            .FirstOrDefault(group => !new[] { "direct", "submenu", "hidden" }.Contains(group.DisplayMode, StringComparer.OrdinalIgnoreCase));
        if (invalidGroup is not null)
            throw new InvalidDataException($"حالت نمایش گروه «{invalidGroup.Title}» باید direct، submenu یا hidden باشد.");

        var allActions = catalog.MainMenus.SelectMany(menu => menu.Groups).SelectMany(group => group.Items).ToArray();
        if (allActions.Any(action => string.IsNullOrWhiteSpace(action.Id) || string.IsNullOrWhiteSpace(action.Title) || string.IsNullOrWhiteSpace(action.OwnerDomain)))
            throw new InvalidDataException("هر گزینهٔ کاتالوگ باید شناسه، عنوان و مالک دامنه داشته باشد.");
        var duplicateActionIds = allActions.GroupBy(action => action.Id, StringComparer.Ordinal).FirstOrDefault(group => group.Count() > 1);
        if (duplicateActionIds is not null)
            throw new InvalidDataException($"شناسهٔ گزینهٔ منو تکراری است: {duplicateActionIds.Key}");

        return catalog;
    }

    // The top-level menu is hover-only. It opens a compact popup beneath the hovered root button.
    // Group rows open a second popup to the LEFT, matching the RTL cascading menus in the reference.
    private void NavMenuButton_MouseEnter(object sender, MouseEventArgs e)
    {
        if (sender is not Button anchor || anchor.DataContext is not MenuRoot root)
            return;

        _menuCloseTimer.Stop();
        CloseGroupMenu();

        // Tax/help child lists were not expanded in the supplied Parsian screenshots. Keep their
        // top-level labels in the exact root order, but do not invent an empty or fabricated popup.
        var hasEvidenceBackedContent = root.Groups.Any(group =>
            !group.DisplayMode.Equals("hidden", StringComparison.OrdinalIgnoreCase) &&
            group.Items.Any(item => !IsPlaceholderItem(item)));
        if (!hasEvidenceBackedContent)
        {
            CloseActiveMenu();
            return;
        }

        OpenMenu(root, anchor);
    }

    private void OpenMenu(MenuRoot root, Button anchor)
    {
        CloseActiveMenu();
        _activeMenu = root;
        _activeMenuAnchor = anchor;
        RootMenuPopup.PlacementTarget = anchor;
        RootMenuPopup.Placement = PlacementMode.Custom;
        RootMenuPopup.CustomPopupPlacementCallback = PlaceRootMenuPopup;
        RootMenuPopup.HorizontalOffset = 0;
        RootMenuPopup.VerticalOffset = 0;
        RootMenuPopup.Child = BuildRootMenuPanel(root);
        RootMenuPopup.IsOpen = true;
    }

    private static CustomPopupPlacement[] PlaceRootMenuPopup(Size popupSize, Size targetSize, Point offset)
    {
        // RTL reference alignment: the dropdown's right edge meets the hovered root menu's right edge.
        // The alternate candidate lets WPF keep the popup on-screen near the left edge of the window.
        return
        [
            new CustomPopupPlacement(
                new Point(targetSize.Width - popupSize.Width, targetSize.Height),
                PopupPrimaryAxis.None),
            new CustomPopupPlacement(new Point(0, targetSize.Height), PopupPrimaryAxis.None)
        ];
    }

    private Border BuildRootMenuPanel(MenuRoot root)
    {
        var rows = new StackPanel { FlowDirection = FlowDirection.RightToLeft };
        var hasContent = false;

        foreach (var group in root.Groups)
        {
            if (group.DisplayMode.Equals("hidden", StringComparison.OrdinalIgnoreCase) || group.Items.Count == 0)
                continue;

            if (group.SeparatorBefore && hasContent)
                rows.Children.Add(CreateMenuSeparator());

            switch (group.DisplayMode.Trim().ToLowerInvariant())
            {
                case "direct":
                    foreach (var item in group.Items)
                    {
                        if (IsPlaceholderItem(item))
                            continue;
                        if (item.SeparatorBefore && rows.Children.Count > 0)
                            rows.Children.Add(CreateMenuSeparator());
                        rows.Children.Add(CreateActionButton(item, root.AccentBrush));
                        hasContent = true;
                    }
                    break;
                case "submenu":
                    rows.Children.Add(CreateGroupButton(group));
                    hasContent = true;
                    break;
                default:
                    throw new InvalidDataException($"حالت نمایش منو برای گروه «{group.Title}» معتبر نیست.");
            }
        }

        if (rows.Children.Count == 0)
        {
            rows.Children.Add(new Border
            {
                Padding = new Thickness(10, 8, 10, 8),
                Child = new TextBlock
                {
                    Text = "جزئیات این منو در تصاویر مرجع باز نشده است؛ گزینه‌ای حدس زده نشده.",
                    Foreground = new SolidColorBrush(Color.FromRgb(100, 116, 139)),
                    FontSize = 12.1,
                    TextWrapping = TextWrapping.Wrap,
                    MaxWidth = 235
                }
            });
        }

        var workAreaHeight = SystemParameters.WorkArea.Height;
        var maxMenuHeight = Math.Max(300d, Math.Min(640d, workAreaHeight - 90d));
        return CreateMenuPopupBorder(rows, 260, maxMenuHeight);
    }

    private static bool IsPlaceholderItem(MenuAction item) =>
        item.Title.Contains("گروه دارای زیرمنو", StringComparison.Ordinal);

    private Button CreateGroupButton(MenuGroup group)
    {
        var row = new DockPanel { FlowDirection = FlowDirection.RightToLeft, LastChildFill = true };
        var title = new TextBlock
        {
            Text = group.Title,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        var arrow = new TextBlock
        {
            Text = "◂",
            FontSize = 15.4,
            Foreground = new SolidColorBrush(Color.FromRgb(100, 116, 139)),
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(7, 0, 0, 0)
        };
        DockPanel.SetDock(arrow, Dock.Left);
        row.Children.Add(arrow);
        row.Children.Add(title);

        var button = new Button
        {
            Style = (Style)FindResource("CascadeMenuButtonStyle"),
            Content = row,
            Tag = group,
            ToolTip = "برای نمایش زیرمنو، نشانگر را روی این گزینه نگه دارید"
        };
        button.MouseEnter += GroupMenuItem_MouseEnter;
        return button;
    }

    private void GroupMenuItem_MouseEnter(object sender, MouseEventArgs e)
    {
        if (sender is not Button anchor || anchor.Tag is not MenuGroup group)
            return;

        _menuCloseTimer.Stop();
        if (_activeGroupPopup?.IsOpen == true && ReferenceEquals(_activeGroupPopup.PlacementTarget, anchor))
            return;

        CloseGroupMenu();
        var rows = new StackPanel { FlowDirection = FlowDirection.RightToLeft };
        var actionableItems = group.Items.Where(item => !IsPlaceholderItem(item)).ToList();

        if (actionableItems.Count == 0)
        {
            rows.Children.Add(new Border
            {
                Padding = new Thickness(10, 8, 10, 8),
                Child = new TextBlock
                {
                    Text = "گزینه‌های این زیرمنو هنوز در کاتالوگ مصوب موجود نیست.",
                    Foreground = new SolidColorBrush(Color.FromRgb(100, 116, 139)),
                    FontSize = 12.1,
                    TextWrapping = TextWrapping.Wrap,
                    MaxWidth = 235
                }
            });
        }
        else
        {
            foreach (var item in actionableItems)
            {
                if (item.SeparatorBefore && rows.Children.Count > 0)
                    rows.Children.Add(CreateMenuSeparator());
                rows.Children.Add(CreateActionButton(item, _activeMenu?.AccentBrush, isNested: true));
            }
        }

        var popup = new Popup
        {
            PlacementTarget = anchor,
            Placement = PlacementMode.Left,
            HorizontalOffset = 0,
            VerticalOffset = 0,
            AllowsTransparency = true,
            StaysOpen = true,
            PopupAnimation = System.Windows.Controls.Primitives.PopupAnimation.Fade,
            Child = CreateMenuPopupBorder(rows, 280, Math.Max(300d, Math.Min(640d, SystemParameters.WorkArea.Height - 90d)))
        };
        _activeGroupPopup = popup;
        popup.IsOpen = true;
    }

    private Button CreateActionButton(MenuAction action, Brush? accent, bool isNested = false)
    {
        var row = new DockPanel { FlowDirection = FlowDirection.RightToLeft, LastChildFill = true };
        var icon = new TextBlock
        {
            Text = GetActionGlyph(action),
            Foreground = accent ?? new SolidColorBrush(Color.FromRgb(100, 116, 139)),
            FontSize = 15.4,
            FontWeight = FontWeights.SemiBold,
            VerticalAlignment = VerticalAlignment.Center,
            Margin = new Thickness(0, 0, 0, 0)
        };
        DockPanel.SetDock(icon, Dock.Right);
        row.Children.Add(icon);

        var shortcut = action.Shortcut;
        if (!string.IsNullOrWhiteSpace(shortcut))
        {
            var shortcutText = new TextBlock
            {
                Text = shortcut,
                Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105)),
                FontSize = 11,
                FlowDirection = FlowDirection.LeftToRight,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(9, 0, 0, 0)
            };
            DockPanel.SetDock(shortcutText, Dock.Left);
            row.Children.Add(shortcutText);
        }

        row.Children.Add(new TextBlock
        {
            Text = action.Title,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
            Margin = new Thickness(5, 0, 0, 0)
        });

        var button = new Button
        {
            Style = (Style)FindResource("CascadeMenuButtonStyle"),
            Content = row,
            Tag = action,
            ToolTip = action.OwnerDomain
        };
        button.Click += MenuOptionButton_Click;
        if (!isNested)
            button.MouseEnter += ActionMenuItem_MouseEnter;
        return button;
    }

    private static string GetActionGlyph(MenuAction action)
    {
        if (action.Id.StartsWith("TRE-", StringComparison.Ordinal))
            return action.Title.StartsWith("لیست", StringComparison.Ordinal) ? "▤" : "▣";
        if (action.Title.Contains("جست", StringComparison.Ordinal)) return "⌕";
        if (action.Title.Contains("اصلاح", StringComparison.Ordinal) || action.Title.Contains("ویرایش", StringComparison.Ordinal)) return "✎";
        if (action.Title.Contains("چاپ", StringComparison.Ordinal)) return "▧";
        if (action.Title.Contains("گزارش", StringComparison.Ordinal) || action.Title.StartsWith("لیست", StringComparison.Ordinal)) return "▤";
        if (action.Title.Contains("ورود", StringComparison.Ordinal) || action.Title.Contains("خروج", StringComparison.Ordinal) || action.Title.Contains("حواله", StringComparison.Ordinal)) return "⇄";
        if (action.Title.Contains("ثبت", StringComparison.Ordinal) || action.Title.Contains("صدور", StringComparison.Ordinal) || action.Title.Contains("تعریف", StringComparison.Ordinal)) return "＋";
        return "•";
    }

    private Border CreateMenuPopupBorder(UIElement content, double width, double maxHeight)
    {
        var scrollViewer = new ScrollViewer
        {
            Content = content,
            MaxHeight = maxHeight,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            CanContentScroll = true
        };
        var border = new Border
        {
            Width = width,
            MaxHeight = maxHeight,
            Background = Brushes.White,
            BorderBrush = new SolidColorBrush(Color.FromRgb(203, 213, 225)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(3),
            Padding = new Thickness(3),
            Effect = new System.Windows.Media.Effects.DropShadowEffect
            {
                Color = Colors.Black,
                BlurRadius = 13,
                ShadowDepth = 3,
                Opacity = 0.18
            },
            Child = scrollViewer
        };
        border.MouseEnter += MenuPopupContent_MouseEnter;
        border.MouseLeave += MenuPopupContent_MouseLeave;
        return border;
    }

    private static Border CreateMenuSeparator() => new()
    {
        Height = 1,
        Background = new SolidColorBrush(Color.FromRgb(226, 232, 240)),
        Margin = new Thickness(4, 3, 4, 3)
    };

    private void ActionMenuItem_MouseEnter(object sender, MouseEventArgs e)
    {
        _menuCloseTimer.Stop();
        // Moving onto a direct action closes the previously open sibling flyout.
        CloseGroupMenu();
    }

    private void MenuPopupContent_MouseEnter(object sender, MouseEventArgs e) => _menuCloseTimer.Stop();

    private void MenuPopupContent_MouseLeave(object sender, MouseEventArgs e)
    {
        _menuCloseTimer.Stop();
        _menuCloseTimer.Start();
    }

    // The close delay lets the pointer cross from a root menu row into the adjacent flyout.
    private void HeaderRoot_MouseLeave(object sender, MouseEventArgs e)
    {
        _menuCloseTimer.Stop();
        _menuCloseTimer.Start();
    }

    private void NavigationHost_MouseLeave(object sender, MouseEventArgs e)
    {
        _menuCloseTimer.Stop();
        _menuCloseTimer.Start();
    }

    private void MenuCloseTimer_Tick(object? sender, EventArgs e)
    {
        _menuCloseTimer.Stop();
        if (_activeMenuAnchor?.IsMouseOver == true ||
            RootMenuPopup.Child?.IsMouseOver == true ||
            _activeGroupPopup?.Child?.IsMouseOver == true)
            return;

        CloseActiveMenu();
    }

    private void CloseGroupMenu()
    {
        if (_activeGroupPopup is null)
            return;

        _activeGroupPopup.IsOpen = false;
        _activeGroupPopup.Child = null;
        _activeGroupPopup = null;
    }

    private void CloseActiveMenu()
    {
        CloseGroupMenu();
        RootMenuPopup.IsOpen = false;
        RootMenuPopup.Child = null;
        _activeMenu = null;
        _activeMenuAnchor = null;
    }

    private void MenuOptionButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not FrameworkElement element || element.Tag is not MenuAction option)
            return;

        if (string.Equals(option.Id, "BASE-P-06", StringComparison.Ordinal))
        {
            ShowPersonsWorkspace();
            return;
        }

        if (option.Id is "ACC-001" or "ACC-002")
        {
            CloseActiveMenu();
            if (!_authenticatedSession.IsUsable || !_authenticatedSession.HasPermission("finance.read"))
            {
                StatusText.Text = "مجوز مشاهدهٔ اسناد حسابداری در نشست جاری وجود ندارد.";
                return;
            }

            var journalWindow = new ManualJournalWindow(_authenticatedSession) { Owner = this };
            journalWindow.ShowDialog();
            return;
        }

        if (option.Id is "ACC-001" or "ACC-002")
        {
            CloseActiveMenu();
            if (!_authenticatedSession.IsUsable || !_authenticatedSession.HasPermission("finance.read"))
            {
                StatusText.Text = "مجوز مشاهدهٔ اسناد حسابداری در نشست جاری وجود ندارد.";
                return;
            }

            var journalWindow = new ManualJournalWindow(_authenticatedSession) { Owner = this };
            journalWindow.ShowDialog();
            return;
        }

        if (option.Id is "ACC-005" or "ACC-006" or "ACC-009")
        {
            CloseActiveMenu();
            if (!_authenticatedSession.IsUsable || !_authenticatedSession.HasPermission("finance.read"))
            {
                StatusText.Text = "مجوز مشاهدهٔ کدینگ حسابداری در نشست جاری وجود ندارد.";
                return;
            }

            var chartWindow = new ChartOfAccountsWindow(_authenticatedSession) { Owner = this };
            chartWindow.ShowDialog();
            return;
        }

        // A planned destination must not replace the dashboard with a generic workspace/tab.
        // Keep the current screen visible and provide honest status feedback until that module exists.
        StatusText.Text = $"بخش «{option.Title}» هنوز پیاده‌سازی نشده است.";
        DetailsText.Text = $"مالک ماژول: {option.OwnerDomain}؛ انتخاب منو صفحه یا تب جدیدی باز نمی‌کند.";
        CloseActiveMenu();
    }

    private void QuickActionButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button button)
            return;

        var title = button.Content switch
        {
            StackPanel stack when stack.Children.OfType<TextBlock>().FirstOrDefault() is { } text => text.Text,
            string content => content,
            _ => button.Tag?.ToString() ?? "عملیات سریع"
        };
        StatusText.Text = $"«{title}» در این پیش‌نمایش فقط نمایشی است.";
        DetailsText.Text = "این عملیات هنوز صفحه یا داده عملیاتی ندارد.";
    }

    private static SolidColorBrush CreateFrozenBrush(string color)
    {
        var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(color)!);
        brush.Freeze();
        return brush;
    }

    private static string ToPersianDigits(int value)
    {
        const string western = "0123456789";
        const string persian = "۰۱۲۳۴۵۶۷۸۹";
        return new string(value.ToString(CultureInfo.InvariantCulture).Select(ch =>
        {
            var index = western.IndexOf(ch);
            return index >= 0 ? persian[index] : ch;
        }).ToArray());
    }

    private void DashboardView_SizeChanged(object sender, SizeChangedEventArgs e) => ApplyDashboardResponsiveLayout();

    private void ApplyDashboardResponsiveLayout()
    {
        if (DashboardView is null || DashboardContentPanel is null)
            return;

        var viewportWidth = DashboardView.ViewportWidth > 0 ? DashboardView.ViewportWidth : DashboardView.ActualWidth;
        var viewportHeight = DashboardView.ViewportHeight > 0 ? DashboardView.ViewportHeight : DashboardView.ActualHeight;
        if (viewportWidth > 0 && viewportHeight > 0)
        {
            // Keep a deliberate 10% breathing area on every side of the dashboard content.
            // The page may scroll; the reception table itself never scrolls vertically.
            var horizontalInset = viewportWidth * 0.10;
            var verticalInset = viewportHeight * 0.10;
            DashboardContentPanel.Margin = new Thickness(horizontalInset, verticalInset, horizontalInset, verticalInset);
        }

        UpdateReceptionGridHeight(ReceptionRows.Count);
    }

    private void UpdateReceptionGridHeight(int visibleRowCount)
    {
        if (ReceptionGrid is null)
            return;

        const double columnHeaderHeight = 48d;
        const double receptionRowHeight = 49d;
        ReceptionGrid.RowHeight = receptionRowHeight;
        // All filtered records are visible together; there is no nested vertical scrollbar.
        ReceptionGrid.Height = columnHeaderHeight + Math.Max(0, visibleRowCount) * receptionRowHeight;
    }

    private void ReceptionTabButton_Click(object sender, RoutedEventArgs e)
    {
        if (sender is not Button button || button.Tag is not string filter)
            return;

        _activeReceptionFilter = filter;
        foreach (var tab in new[] { TabDeliveryToday, TabIntakeToday, TabTech, TabPartner, TabAll })
        {
            tab.Background = Brushes.Transparent;
            tab.Foreground = new SolidColorBrush(Color.FromRgb(71, 85, 105));
            tab.FontWeight = FontWeights.Medium;
        }
        button.Background = new SolidColorBrush(Color.FromRgb(239, 246, 255));
        button.Foreground = new SolidColorBrush(Color.FromRgb(29, 78, 216));
        button.FontWeight = FontWeights.SemiBold;
        RefreshReceptionRows();
    }

    private void ReceptionSearchBox_TextChanged(object sender, TextChangedEventArgs e) => RefreshReceptionRows();

    private void ReceptionStatusFilter_SelectionChanged(object sender, SelectionChangedEventArgs e) => RefreshReceptionRows();

    private void SortByPriorityButton_Click(object sender, RoutedEventArgs e)
    {
        _allReceptionRows.Sort((left, right) => right.IsUrgent.CompareTo(left.IsUrgent));
        RefreshReceptionRows();
        StatusText.Text = _receptionDataLoaded
            ? "فهرست پذیرش بر اساس اولویت مرتب شد."
            : "داده‌ای از سرویس پذیرش دریافت نشده است؛ اولویت‌بندی پس از اتصال سرویس فعال می‌شود.";
    }

    private void UpdateReceptionTabCounts()
    {
        // A missing data connection is not the same as a real zero count.
        // Keep counts unknown until an authoritative reception source has loaded.
        if (!_receptionDataLoaded)
        {
            if (TabDeliveryTodayCount is not null) TabDeliveryTodayCount.Text = "—";
            if (TabIntakeTodayCount is not null) TabIntakeTodayCount.Text = "—";
            if (TabTechCount is not null) TabTechCount.Text = "—";
            if (TabPartnerCount is not null) TabPartnerCount.Text = "—";
            if (TabAllCount is not null) TabAllCount.Text = "—";
            return;
        }

        if (TabDeliveryTodayCount is not null)
            TabDeliveryTodayCount.Text = ToPersianDigits(_allReceptionRows.Count(x => x.DueDate.Contains("امروز", StringComparison.Ordinal) && x.Status != "تحویل داده شده"));
        if (TabIntakeTodayCount is not null)
            TabIntakeTodayCount.Text = ToPersianDigits(_allReceptionRows.Count(x => x.IsReceivedToday));
        if (TabTechCount is not null)
            TabTechCount.Text = ToPersianDigits(_allReceptionRows.Count(x => x.Category == "tech"));
        if (TabPartnerCount is not null)
            TabPartnerCount.Text = ToPersianDigits(_allReceptionRows.Count(x => x.CustomerType == "همکار"));
        if (TabAllCount is not null)
            TabAllCount.Text = ToPersianDigits(_allReceptionRows.Count);
    }

    private void RefreshReceptionRows()
    {
        if (ReceptionGrid is null || ReceptionSearchBox is null || ReceptionStatusFilter is null)
            return;

        var query = ReceptionSearchBox.Text?.Trim() ?? string.Empty;
        var status = (ReceptionStatusFilter.SelectedItem as ComboBoxItem)?.Tag?.ToString() ?? "all";
        IEnumerable<ReceptionRow> rows = _allReceptionRows;

        rows = _activeReceptionFilter switch
        {
            "deliveryToday" => rows.Where(x => x.DueDate.Contains("امروز", StringComparison.Ordinal) && x.Status != "تحویل داده شده"),
            "intakeToday" => rows.Where(x => x.IsReceivedToday),
            "tech" => rows.Where(x => x.Category == "tech"),
            "partner" => rows.Where(x => x.CustomerType == "همکار"),
            _ => rows
        };

        if (!string.Equals(status, "all", StringComparison.Ordinal))
            rows = rows.Where(x => string.Equals(x.Status, status, StringComparison.Ordinal));

        if (query.Length > 0)
        {
            rows = rows.Where(x => x.Code.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.Customer.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.CustomerPhone.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.Device.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.Problem.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.Technician.Contains(query, StringComparison.OrdinalIgnoreCase) ||
                                   x.Status.Contains(query, StringComparison.OrdinalIgnoreCase));
        }

        var result = rows.ToList();
        UpdateReceptionTabCounts();
        ReceptionRows.Clear();
        foreach (var row in result)
            ReceptionRows.Add(row);

        UpdateReceptionGridHeight(result.Count);
    }

    private void MainWindow_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape && RootMenuPopup.IsOpen)
        {
            CloseActiveMenu();
            e.Handled = true;
        }
    }

    private void UpdatePersianClock()
    {
        var now = DateTime.Now;
        var calendar = new PersianCalendar();
        var culture = CultureInfo.GetCultureInfo("fa-IR");
        var dayName = culture.DateTimeFormat.GetDayName(now.DayOfWeek);
        var months = new[] { "فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند" };
        LiveDateTimeText.Text = $"{dayName} {calendar.GetDayOfMonth(now)} {months[calendar.GetMonth(now) - 1]} {calendar.GetYear(now)} — {now:HH:mm}";
    }

    private bool _personsLogoutCompletedBeforeClose;
    private bool _authenticatedSessionCloseStarted;

    protected override async void OnClosing(CancelEventArgs e)
    {
        if (_personsLogoutCompletedBeforeClose)
        {
            base.OnClosing(e);
            return;
        }

        // Only the first close request may perform the asynchronous app-wide logout.
        // Re-entrant close requests must remain cancelled until that cleanup finishes.
        if (_authenticatedSessionCloseStarted)
        {
            e.Cancel = true;
            return;
        }

        _authenticatedSessionCloseStarted = true;
        e.Cancel = true;
        try
        {
            await ClosePersonsWorkspaceAsync();
        }
        finally
        {
            _personsLogoutCompletedBeforeClose = true;
            Close();
        }
    }

    protected override void OnClosed(EventArgs e)
    {
        _menuCloseTimer.Stop();
        _clockTimer.Stop();
        CloseActiveMenu();
        base.OnClosed(e);
    }

    public sealed record ReceptionRow(
        string Code,
        string Customer,
        string Device,
        string Problem,
        string Technician,
        string CustomerType,
        string DueDate,
        string Estimate,
        string Status,
        string Category,
        bool IsUrgent,
        string CustomerPhone,
        bool IsReceivedToday)
    {
        // Explicit business-color rules, rendered in the dedicated right-edge marker column:
        // urgent = dark red; partner = purple; due today = orange; tomorrow/day-after = green.
        // Delivered rows are neutral because they are no longer pending delivery.
        public SolidColorBrush MarkerBrush => IsDelivered
            ? DefaultMarkerBrush
            : IsUrgent
                ? UrgentMarkerBrush
                : string.Equals(CustomerType, "همکار", StringComparison.Ordinal)
                    ? PartnerMarkerBrush
                    : DueDate.Contains("امروز", StringComparison.Ordinal)
                        ? TodayDeliveryMarkerBrush
                        : DueDate.Contains("فردا", StringComparison.Ordinal) || DueDate.Contains("پس‌فردا", StringComparison.Ordinal)
                            ? LaterDeliveryMarkerBrush
                            : DefaultMarkerBrush;

        public string MarkerLabel => IsDelivered
            ? "تحویل داده شده"
            : IsUrgent
                ? "تحویل فوری · قرمز پررنگ"
                : string.Equals(CustomerType, "همکار", StringComparison.Ordinal)
                    ? "ورودی همکار · بنفش"
                    : DueDate.Contains("امروز", StringComparison.Ordinal)
                        ? "موعد تحویل امروز · نارنجی"
                        : DueDate.Contains("فردا", StringComparison.Ordinal) || DueDate.Contains("پس‌فردا", StringComparison.Ordinal)
                            ? "موعد تحویل فردا یا پس‌فردا · سبز"
                            : "موعد تحویل مشخص نشده";

        public bool IsDelivered => string.Equals(Status, "تحویل داده شده", StringComparison.Ordinal);
    }

    public sealed record StatisticBarRow(string Label, string Count, double Percent, double BarHeight, SolidColorBrush BarBrush);
}

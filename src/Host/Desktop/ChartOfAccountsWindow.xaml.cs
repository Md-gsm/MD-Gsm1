using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MDGsm.Client;
using MDGsm.Host.Client;

namespace MDGsm.Desktop;

public partial class ChartOfAccountsWindow : Window
{
    private readonly AuthenticatedIdentityAccessSession _session;
    private bool _loadInProgress;

    internal ChartOfAccountsWindow(AuthenticatedIdentityAccessSession session)
    {
        ArgumentNullException.ThrowIfNull(session);
        if (!session.IsUsable || !session.HasPermission("finance.read"))
            throw new InvalidOperationException("A live session with finance.read is required to open the chart of accounts.");

        _session = session;
        InitializeComponent();
    }

    private async void ChartOfAccountsWindow_Loaded(object sender, RoutedEventArgs e)
    {
        EffectiveDatePicker.SelectedDate ??= DateTime.Today;
        await LoadCatalogAsync();
    }

    private async void ReloadButton_Click(object sender, RoutedEventArgs e) =>
        await LoadCatalogAsync();

    private async void SearchBox_KeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Enter)
            return;

        e.Handled = true;
        await LoadCatalogAsync();
    }

    private async Task LoadCatalogAsync()
    {
        if (_loadInProgress)
            return;

        if (!_session.IsUsable || !_session.HasPermission("finance.read"))
        {
            StatusText.Text = "نشست معتبر یا مجوز مشاهدهٔ حسابداری در دسترس نیست.";
            return;
        }

        _loadInProgress = true;
        ReloadButton.IsEnabled = false;
        StatusText.Text = "در حال دریافت نسخهٔ جاری کدینگ از سرور...";
        try
        {
            var group = (GroupFilter.SelectedItem as ComboBoxItem)?.Tag?.ToString();
            var lifecycle = (LifecycleFilter.SelectedItem as ComboBoxItem)?.Tag?.ToString();
            var effectiveDate = DateOnly.FromDateTime((EffectiveDatePicker.SelectedDate ?? DateTime.Today).Date);
            var catalog = await _session.Connection.ChartOfAccountsApiClient.GetCatalogAsync(
                _session.AccessToken,
                SearchBox.Text,
                string.IsNullOrWhiteSpace(group) ? null : group,
                string.IsNullOrWhiteSpace(lifecycle) ? null : lifecycle,
                effectiveDate: effectiveDate);

            BuildTree(catalog);
            StatusText.Text =
                $"{ToPersianDigits(catalog.MatchedAccountCount)} نتیجه از {ToPersianDigits(catalog.TotalAccountCount)} حساب؛ " +
                $"{ToPersianDigits(catalog.VisibleAccountCount)} گره درخت نمایش داده شده است. " +
                $"نسخهٔ درخت: {ToPersianDigits(catalog.HierarchyVersion)} · " +
                $"تاریخ ارزیابی: {FormatPersianDate(catalog.EffectiveDate)}";
        }
        catch (ApiClientException exception)
        {
            StatusText.Text = exception.StatusCode switch
            {
                System.Net.HttpStatusCode.Unauthorized => "نشست کاربری منقضی یا لغو شده است؛ دوباره وارد شوید.",
                System.Net.HttpStatusCode.Forbidden => "مجوز مشاهدهٔ کدینگ حسابداری برای این حساب فعال نیست.",
                System.Net.HttpStatusCode.ServiceUnavailable => "سرویس حسابداری یا پایگاه داده موقتاً در دسترس نیست.",
                _ => "دریافت کدینگ ناموفق بود. وضعیت پاسخ: " + (int)exception.StatusCode
            };
        }
        catch (Exception exception) when (exception is HttpRequestException or TaskCanceledException or InvalidDataException)
        {
            StatusText.Text = "ارتباط با سرویس کدینگ حسابداری برقرار نشد.";
        }
        finally
        {
            ReloadButton.IsEnabled = true;
            _loadInProgress = false;
        }
    }

    private void BuildTree(ChartOfAccountsCatalogResponse catalog)
    {
        AccountsTree.Items.Clear();
        foreach (var group in catalog.Groups.OrderBy(item => item.Ordinal))
        {
            var groupNode = new TreeViewItem
            {
                Header = group.DisplayTitle,
                IsExpanded = true,
                FontWeight = FontWeights.SemiBold,
                Foreground = Brush("#1E3A5F")
            };

            if (group.Accounts.Count == 0)
            {
                groupNode.Items.Add(new TreeViewItem
                {
                    Header = "حسابی با این فیلتر پیدا نشد.",
                    IsEnabled = false,
                    Foreground = Brush("#94A3B8")
                });
            }
            else
            {
                foreach (var account in group.Accounts)
                    groupNode.Items.Add(CreateAccountNode(account));
            }

            AccountsTree.Items.Add(groupNode);
        }
    }

    private static TreeViewItem CreateAccountNode(ChartOfAccountsAccountDto account)
    {
        var title = $"{account.AccountCode}  ·  {account.TitleFa}";
        if (account.IsContextNode)
            title += "  (مسیر والد)";
        var node = new TreeViewItem
        {
            Header = title,
            Tag = account,
            IsExpanded = account.IsContextNode || account.Level == 2,
            Foreground = account.IsContextNode ? Brush("#64748B") : Brush("#0F172A"),
            FontWeight = account.Level == 2 ? FontWeights.SemiBold : FontWeights.Normal
        };

        foreach (var child in account.Children)
            node.Items.Add(CreateAccountNode(child));
        return node;
    }

    private void AccountsTree_SelectedItemChanged(object sender, RoutedPropertyChangedEventArgs<object> e)
    {
        if (e.NewValue is TreeViewItem { Tag: ChartOfAccountsAccountDto account })
            ShowAccountDetails(account);
        else if (e.NewValue is TreeViewItem { Tag: null })
            ShowEmptyDetails();
    }

    private void ShowEmptyDetails()
    {
        AccountDetails.Children.Clear();
        AddText("انتخاب حساب", "برای مشاهدهٔ کارت حساب، یک حساب را از درخت انتخاب کنید.", true);
    }

    private void ShowAccountDetails(ChartOfAccountsAccountDto account)
    {
        AccountDetails.Children.Clear();

        AddText($"{account.AccountCode} · {account.TitleFa}", account.TitleEn, true, 20);
        if (account.IsContextNode)
            AddNotice("این سرفصل فقط برای نمایش مسیر والدِ نتیجهٔ جست‌وجو آمده است؛ خود سرفصل با جست‌وجو منطبق نشده است.");

        AddSection("وضعیت و ساختار");
        AddPair("شناسه حساب", account.AccountId.ToString("D"));
        AddPair("گروه", account.AccountGroupCode);
        AddPair("سطح", account.Level == 2 ? "معین / سطح ۲" : "تفصیلی / سطح ۳");
        AddPair("والد", account.ParentAccountCode ?? account.ParentNodeCode);
        AddPair("وضعیت چرخه عمر", account.LifecycleStatus ?? "نامشخص");
        AddPair("وضعیت Canonical", account.CanonicalStatus);
        AddPair("دامنه انتشار", account.ReleaseScope);
        AddPair("نسخه تعریف", ToPersianDigits(account.DefinitionVersion));
        AddPair("نسخه درخت", ToPersianDigits(account.HierarchyVersion));

        AddSection("ویژگی‌های حساب");
        AddPair("طبقه حساب", account.AccountClass ?? "حل‌نشده");
        AddPair("ماهیت", account.Nature ?? "حل‌نشده");
        AddPair("مانده طبیعی", account.NormalBalance ?? "حل‌نشده");
        AddPair("تاریخ اثر از", FormatPersianDate(account.EffectiveFrom) ?? "تعریف نشده");
        AddPair("تاریخ اثر تا", FormatPersianDate(account.EffectiveTo) ?? "بدون پایان");
        AddPair("دلیل تعریف", account.DefinitionReason);

        AddSection("کنترل ثبت مستقیم");
        AddPair("وضعیت Posting", account.PostingEligibility);
        AddPair("Postable", RenderBoolean(account.Postable));
        AddPair("Direct Posting Allowed", RenderBoolean(account.DirectPostingAllowed));
        AddNotice("فعال‌بودن حساب در کدینگ به‌تنهایی مجوز ثبت سند نیست. پذیرش Rule و مجوز مستقل Posting همچنان الزامی است.");

        AddSection("دسترسی مؤثر سه کانال حسابداری");
        AddPair("تاریخ ارزیابی", FormatPersianDate(account.EffectiveAccess.EvaluatedOn));
        AddPair("Manual Journal", account.EffectiveAccess.Manual.Status);
        AddPair("مانع Manual", account.EffectiveAccess.Manual.BlockerCode ?? "مجاز در تاریخ ارزیابی");
        AddPair("نسخه مجوز Manual", account.EffectiveAccess.Manual.AuthorizationVersion is { } manualVersion
            ? ToPersianDigits(manualVersion) : "ثبت نشده");
        AddPair("تصمیم Manual", account.EffectiveAccess.Manual.DecisionRef is { } manualDecision
            ? $"{manualDecision} · نسخه {account.EffectiveAccess.Manual.DecisionVersion}" : "بدون تصمیم مؤثر");
        AddPair("شاهد Manual", account.EffectiveAccess.Manual.SourceLocator ?? "ثبت نشده");
        AddDivider();
        AddPair("Opening Balance", account.EffectiveAccess.Opening.Status);
        AddPair("مانع Opening", account.EffectiveAccess.Opening.BlockerCode ?? "مجاز در تاریخ ارزیابی");
        AddPair("نسخه مجوز افتتاحیه", account.EffectiveAccess.Opening.EligibilityVersion is { } openingVersion
            ? ToPersianDigits(openingVersion) : "ثبت نشده");
        AddPair("سمت افتتاحیه", account.EffectiveAccess.Opening.NormalSide ?? "تعیین نشده");
        AddPair("تصمیم افتتاحیه", account.EffectiveAccess.Opening.DecisionRef is { } openingDecision
            ? $"{openingDecision} · نسخه {account.EffectiveAccess.Opening.DecisionVersion}" : "بدون تصمیم مؤثر");
        AddPair("شاهد افتتاحیه", account.EffectiveAccess.Opening.SourceLocator ?? "ثبت نشده");
        AddDivider();
        AddPair("Automatic Posting", account.EffectiveAccess.Automatic.Status);
        AddPair("مانع Automatic", account.EffectiveAccess.Automatic.BlockerCode ?? "صرفاً وابسته به رویداد/خط");
        AddPair("رویدادهای کاندید", ToPersianDigits(account.EffectiveAccess.Automatic.CandidateEventCount));
        AddPair("Validator فعال", ToPersianDigits(account.EffectiveAccess.Automatic.ActiveValidatorCount));
        AddPair("Rule پذیرفته‌شده", ToPersianDigits(account.EffectiveAccess.Automatic.AcceptedRuleCount));
        AddNotice("EVENT_SCOPED مجوز عمومی حساب نیست. تصمیم نهایی هر خط فقط در Posting Writer مرکزی و با کنترل رویداد، Rule، Validator، مالیات و دوره مالی انجام می‌شود.");

        AddSection("منشأ و تصمیمات");
        AddPair("تصمیم عنوان", account.TitleDecisionRef);
        AddPair("منبع رجیستری", $"{account.RegistrySourceRef} · نسخه {account.RegistrySourceVersion}");
        AddPair("محل منبع رجیستری", account.RegistrySourceLocator);
        AddPair("منبع سلسله‌مراتب", $"{account.HierarchySourceRef} · نسخه {account.HierarchySourceVersion}");
        AddPair("تصمیم سلسله‌مراتب", $"{account.HierarchyDecisionRef} · نسخه {account.HierarchyDecisionVersion}");

        AddSection("شواهد منشأ تعریف حساب");
        foreach (var evidence in account.DefinitionSources.OrderBy(item => item.AttributeName, StringComparer.Ordinal)
                     .ThenBy(item => item.SourceRef, StringComparer.Ordinal))
        {
            AddPair("ویژگی تعریف", evidence.AttributeName);
            AddPair("نوع منبع", evidence.SourceKind);
            AddPair("وضعیت شاهد", evidence.EvidenceStatus);
            AddPair("منبع", $"{evidence.SourceRef} · نسخه {evidence.SourceVersion}");
            AddPair("محل شاهد", evidence.SourceLocator);
            AddPair("مقدار مستند", FormatJson(evidence.SourceValue));
            if (!string.IsNullOrWhiteSpace(evidence.DecisionRef))
                AddPair("تصمیم", $"{evidence.DecisionRef} · نسخه {evidence.DecisionVersion}");
            AddDivider();
        }

        AddSection("شواهد ساختار درخت");
        foreach (var evidence in account.HierarchyEvidence.OrderBy(item => item.AttributeName, StringComparer.Ordinal))
        {
            AddPair("ویژگی ساختاری", evidence.AttributeName);
            AddPair("نوع منبع", evidence.SourceKind);
            AddPair("وضعیت شاهد", evidence.EvidenceStatus);
            AddPair("منبع", $"{evidence.SourceRef} · نسخه {evidence.SourceVersion}");
            AddPair("محل شاهد", evidence.SourceLocator);
            AddPair("مقدار مستند", FormatJson(evidence.SourceValue));
            if (!string.IsNullOrWhiteSpace(evidence.DecisionRef))
                AddPair("تصمیم", $"{evidence.DecisionRef} · نسخه {evidence.DecisionVersion}");
            AddDivider();
        }

        if (account.Subledger is { } subledger)
        {
            AddSection("قرارداد زیرمعین و تطبیق");
            AddPair("وضعیت قرارداد", subledger.ContractStatus);
            AddPair("مالک دفترکل", subledger.GlOwnerModule);
            AddPair("مالک داده", subledger.DataOwnerModule);
            AddPair("مالک رویداد مبدأ", subledger.SourceOwnerModule);
            AddPair("نوع زیرمعین", subledger.SubledgerType);
            AddPair("روش تطبیق", subledger.ReconciliationMethod);
            AddPair("حساب کنترل دفترکل", subledger.GlControlAccountCode ?? "تعیین نشده");
            AddPair("ابعاد لازم", string.Join("، ", subledger.RequiredDimensions));
            AddPair("شواهد لازم", string.Join("، ", subledger.RequiredSourceEvidence));
            AddPair("وضعیت Posting زیرمعین", subledger.PostingEligibility);
            AddPair("تطبیق Runtime فعال", subledger.RuntimeReconciliationEnabled ? "بله" : "خیر");
            AddCode(subledger.ContractPayloadJson);
        }

        AddSection("۱۲ ویژگی سازگاری و گیت‌های امنیتی");
        foreach (var feature in account.Features.OrderBy(item => item.FeatureName, StringComparer.Ordinal))
        {
            AddPair(feature.FeatureName, feature.FeatureStatus);
            AddPair("  مقدار Canonical", FormatJson(feature.CanonicalValue));
            if (feature.CandidateValue is { } candidate && candidate.ValueKind != JsonValueKind.Null)
                AddPair("  مقدار پیشنهادی", FormatJson(candidate));
            AddPair("  منبع", $"{feature.SourceKind} · {feature.SourceRef} · نسخه {feature.SourceVersion}");
            AddPair("  محل شاهد", feature.SourceLocator);
            if (!string.IsNullOrWhiteSpace(feature.DecisionRef))
                AddPair("  تصمیم", $"{feature.DecisionRef} · نسخه {feature.DecisionVersion}");
            if (!string.IsNullOrWhiteSpace(feature.Rationale))
                AddPair("  توضیح", feature.Rationale);
            AddDivider();
        }

        AddSection("۳۰ فیلد Canonical و شواهد Domain");
        foreach (var field in account.CanonicalFields.OrderBy(item => item.FieldName, StringComparer.Ordinal))
        {
            AddPair(field.FieldName, field.FieldStatus);
            AddPair("  مقدار Canonical", FormatJson(field.CanonicalValue));
            if (field.CandidateValue is { } candidate && candidate.ValueKind != JsonValueKind.Null)
                AddPair("  مقدار پیشنهادی", FormatJson(candidate));
            AddPair("  منبع", $"{field.SourceKind} · {field.SourceRef} · نسخه {field.SourceVersion}");
            AddPair("  وضعیت منبع", field.SourceEvidenceStatus);
            AddPair("  محل شاهد", field.SourceLocator);
            if (!string.IsNullOrWhiteSpace(field.DecisionRef))
                AddPair("  تصمیم", $"{field.DecisionRef} · نسخه {field.DecisionVersion}");
            if (!string.IsNullOrWhiteSpace(field.Rationale))
                AddPair("  مانع/توضیح", field.Rationale);
            AddDivider();
        }
    }

    private void AddSection(string title)
    {
        AccountDetails.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = 14,
            FontWeight = FontWeights.Bold,
            Foreground = Brush("#1E3A5F"),
            Margin = new Thickness(0, 15, 0, 6)
        });
    }

    private void AddText(string title, string? subtitle, bool strong, double size = 14)
    {
        AccountDetails.Children.Add(new TextBlock
        {
            Text = title,
            FontSize = size,
            FontWeight = strong ? FontWeights.SemiBold : FontWeights.Normal,
            Foreground = Brush("#0F172A"),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 2, 0, 3)
        });
        if (!string.IsNullOrWhiteSpace(subtitle))
        {
            AccountDetails.Children.Add(new TextBlock
            {
                Text = subtitle,
                Foreground = Brush("#64748B"),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 8)
            });
        }
    }

    private void AddPair(string label, string? value)
    {
        var panel = new Grid { Margin = new Thickness(0, 3, 0, 3) };
        panel.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(155) });
        panel.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var labelBlock = new TextBlock
        {
            Text = label,
            Foreground = Brush("#64748B"),
            TextWrapping = TextWrapping.Wrap,
            Margin = new Thickness(0, 0, 8, 0)
        };
        var valueBlock = new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(value) ? "—" : value,
            Foreground = Brush("#0F172A"),
            TextWrapping = TextWrapping.Wrap,
            TextAlignment = TextAlignment.Left
        };
        Grid.SetColumn(labelBlock, 0);
        Grid.SetColumn(valueBlock, 1);
        panel.Children.Add(labelBlock);
        panel.Children.Add(valueBlock);
        AccountDetails.Children.Add(panel);
    }

    private void AddCode(string text)
    {
        AccountDetails.Children.Add(new TextBox
        {
            Text = text,
            IsReadOnly = true,
            TextWrapping = TextWrapping.Wrap,
            AcceptsReturn = true,
            MaxHeight = 170,
            Background = Brush("#F8FAFC"),
            BorderBrush = Brush("#E2E8F0"),
            Margin = new Thickness(0, 4, 0, 6)
        });
    }

    private void AddNotice(string text)
    {
        AccountDetails.Children.Add(new Border
        {
            Background = Brush("#EFF6FF"),
            BorderBrush = Brush("#BFDBFE"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(5),
            Padding = new Thickness(9),
            Margin = new Thickness(0, 5, 0, 8),
            Child = new TextBlock
            {
                Text = text,
                TextWrapping = TextWrapping.Wrap,
                Foreground = Brush("#1E40AF")
            }
        });
    }

    private void AddDivider() =>
        AccountDetails.Children.Add(new Border
        {
            Height = 1,
            Background = Brush("#E2E8F0"),
            Margin = new Thickness(0, 6, 0, 4)
        });

    private static string? FormatPersianDate(DateOnly? value)
    {
        if (value is null)
            return null;

        var date = value.Value;
        var calendar = new PersianCalendar();
        var gregorian = date.ToDateTime(TimeOnly.MinValue, DateTimeKind.Unspecified);
        return $"{ToPersianDigits(calendar.GetYear(gregorian))}/{ToPersianDigits(calendar.GetMonth(gregorian))}/{ToPersianDigits(calendar.GetDayOfMonth(gregorian))}";
    }

    private static string FormatJson(JsonElement value) =>
        value.ValueKind == JsonValueKind.Undefined ? "—" : value.ToString();

    private static string RenderBoolean(bool? value) => value switch
    {
        true => "بله",
        false => "خیر",
        null => "نامشخص"
    };

    private static SolidColorBrush Brush(string color)
    {
        var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(color)!);
        brush.Freeze();
        return brush;
    }

    private static string ToPersianDigits(int value)
    {
        const string western = "0123456789";
        const string persian = "۰۱۲۳۴۵۶۷۸۹";
        return new string(value.ToString(CultureInfo.InvariantCulture).Select(character =>
        {
            var index = western.IndexOf(character);
            return index >= 0 ? persian[index] : character;
        }).ToArray());
    }
}

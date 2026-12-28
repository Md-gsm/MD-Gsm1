using System.IO;
using System.Collections.ObjectModel;
using System.Globalization;
using System.Numerics;
using System.Net.Http;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using MDGsm.Accounting.Contracts;
using MDGsm.Client;
using MDGsm.Host.Client;

namespace MDGsm.Desktop;

public partial class ManualJournalWindow : Window
{
    private readonly AuthenticatedIdentityAccessSession _session;
    private readonly PersianCalendar _persianCalendar=new();
    private bool _loading;
    private bool _refreshing;
    private Guid? _currentJournalId;
    private long _currentVersion;
    private string? _currentStatus;
    private ManualJournalCreateRequest? _pendingCreate;
    private ManualJournalDraftUpdateRequest? _pendingUpdate;
    private ManualJournalFinalizeRequest? _pendingFinalize;

    public ObservableCollection<ManualJournalListItem> Journals { get; }=[];
    public ObservableCollection<ManualJournalAccountOption> AllowedAccounts { get; }=[];
    public ObservableCollection<ManualJournalLineRow> Lines { get; }=[];
    public ObservableCollection<FiscalPeriodChoice> FiscalPeriods { get; }=[];
    public ManualJournalLineRow? SelectedLine { get; set; }

    internal ManualJournalWindow(AuthenticatedIdentityAccessSession session)
    {
        ArgumentNullException.ThrowIfNull(session);
        if(!session.IsUsable||!session.HasPermission("finance.read"))
            throw new InvalidOperationException("A live session with finance.read is required to open Manual Journals.");

        _session=session;
        InitializeComponent();
        DataContext=this;
        JournalListBox.ItemsSource=Journals;
        JournalLinesGrid.ItemsSource=Lines;
        FiscalPeriodComboBox.ItemsSource=FiscalPeriods;
        JournalKindComboBox.SelectedIndex=0;
        JournalDateBox.Text=FormatPersianDate(DateOnly.FromDateTime(DateTime.Today));
        UpdateCommandAvailability();
    }

    private async void ManualJournalWindow_Loaded(object sender,RoutedEventArgs e) =>
        await ReloadAsync();

    private async void ReloadButton_Click(object sender,RoutedEventArgs e) =>
        await ReloadAsync();

    private async void FiscalPeriodComboBox_SelectionChanged(object sender,SelectionChangedEventArgs e)
    {
        if(_loading||!IsLoaded)return;
        await ReloadAllowedAccountsAsync();
        UpdateCommandAvailability();
    }

    private void JournalDateBox_TextChanged(object sender,TextChangedEventArgs e)
    {
        if(!_loading)UpdateCommandAvailability();
    }

    private async void JournalDateBox_LostFocus(object sender,RoutedEventArgs e)
    {
        if(!_loading)await ReloadAllowedAccountsAsync();
    }

    private void JournalKindComboBox_SelectionChanged(object sender,SelectionChangedEventArgs e)
    {
        if(_loading||!IsLoaded)return;
        ParentJournalIdBox.IsEnabled=CurrentJournalKind is "CORRECTION" or "REVERSAL";
        UpdateCommandAvailability();
    }

    private async void JournalListBox_SelectionChanged(object sender,SelectionChangedEventArgs e)
    {
        if(_loading||JournalListBox.SelectedItem is not ManualJournalListItem selected)return;
        await LoadJournalAsync(selected);
    }

    private void AddLineButton_Click(object sender,RoutedEventArgs e)
    {
        if(AllowedAccounts.Count==0)
        {
            AuthorizationNotice.Text="هیچ حسابی مجوز معتبر Manual ALLOW ندارد؛ ابتدا تصمیم مستند مالک برای حساب لازم است.";
            return;
        }
        Lines.Add(new ManualJournalLineRow(Lines.Count+1));
        UpdateCommandAvailability();
    }

    private void RemoveLineButton_Click(object sender,RoutedEventArgs e)
    {
        if(JournalLinesGrid.SelectedItem is not ManualJournalLineRow selected)return;
        Lines.Remove(selected);
        RenumberLines();
        UpdateCommandAvailability();
    }

    private async void NewJournalButton_Click(object sender,RoutedEventArgs e)
    {
        if(_pendingCreate is not null||_pendingUpdate is not null||_pendingFinalize is not null)
        {
            StatusText.Text="ابتدا نتیجهٔ فرمان قبلی را با بازخوانی/تکرار همان شناسه روشن کنید؛ سپس سند جدید بسازید.";
            return;
        }

        _loading=true;
        JournalListBox.SelectedItem=null;
        _loading=false;
        _pendingCreate=null;
        _pendingUpdate=null;
        _pendingFinalize=null;
        ClearEditor();
        JournalKindComboBox.SelectedIndex=0;
        JournalDateBox.Text=FormatPersianDate(DateOnly.FromDateTime(DateTime.Today));
        DocumentReferenceBox.Clear();
        ParentJournalIdBox.Clear();
        MemoBox.Clear();
        var today=DateOnly.FromDateTime(DateTime.Today);
        var selected=FiscalPeriods.FirstOrDefault(x=>x.AllowsPostingDate(today))??FiscalPeriods.LastOrDefault(x=>x.Period.Status=="Open");
        FiscalPeriodComboBox.SelectedItem=selected;
        StatusText.Text="فرم سند جدید آماده است؛ نوع سند و دورهٔ باز را انتخاب کنید.";
        await ReloadAllowedAccountsAsync();
        UpdateCommandAvailability();
    }

    private async void CreateDraftButton_Click(object sender,RoutedEventArgs e) =>
        await CreateDraftAsync();

    private async void SaveDraftButton_Click(object sender,RoutedEventArgs e) =>
        await SaveDraftAsync();

    private async void FinalizeButton_Click(object sender,RoutedEventArgs e) =>
        await FinalizeAsync();

    private async Task ReloadAsync()
    {
        if(_refreshing)return;
        if(!RequireLiveSession())return;
        _refreshing=true;
        _loading=true;
        ReloadButton.IsEnabled=false;
        StatusText.Text="در حال دریافت دوره‌های مالی و اسناد ثبت‌شده از سرور...";
        try
        {
            var periods=await _session.Connection.FiscalPeriodApiClient.GetPeriodsAsync(_session.AccessToken);
            var openPeriods=periods.OrderBy(x=>x.StartsOn).ToArray();
            var previouslySelected=(FiscalPeriodComboBox.SelectedItem as FiscalPeriodChoice)?.Period.PeriodId;
            FiscalPeriods.Clear();
            foreach(var period in openPeriods)
                FiscalPeriods.Add(new FiscalPeriodChoice(period,BuildPeriodLabel(period)));
            FiscalPeriodComboBox.SelectedItem=FiscalPeriods.FirstOrDefault(x=>x.Period.PeriodId==previouslySelected)
                ??FiscalPeriods.LastOrDefault();

            var rows=await _session.Connection.ManualJournalApiClient.ListAsync(_session.AccessToken,limit:200);
            Journals.Clear();
            foreach(var row in rows)Journals.Add(row);

            if(_currentJournalId is Guid current)
            {
                var currentRow=Journals.FirstOrDefault(x=>x.JournalId==current);
                if(currentRow is not null)
                {
                    JournalListBox.SelectedItem=currentRow;
                    _loading=false;
                    await LoadJournalAsync(currentRow);
                }
                else ClearEditor();
            }
            else if(Journals.Count>0)
            {
                var first=Journals[0];
                JournalListBox.SelectedItem=first;
                _loading=false;
                await LoadJournalAsync(first);
            }
            else ClearEditor();

            await ReloadAllowedAccountsAsync();
            StatusText.Text=FiscalPeriods.Count==0
                ?"دورهٔ مالی باز در دسترس نیست؛ ثبت یا نهایی‌سازی سند امکان‌پذیر نیست."
                :$"{ToPersianDigits(Journals.Count)} سند از سرور دریافت شد؛ فقط حساب‌های دارای مجوز نسخه‌دار نمایش داده می‌شوند.";
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            ShowApiError("بازیابی اطلاعات حسابداری",exception);
        }
        finally
        {
            _loading=false;
            _refreshing=false;
            ReloadButton.IsEnabled=true;
            UpdateCommandAvailability();
        }
    }

    private async Task ReloadAllowedAccountsAsync()
    {
        if(!TryParsePersianDate(JournalDateBox.Text,out var selectedDate))
        {
            AllowedAccounts.Clear();
            AuthorizationNotice.Text="ابتدا تاریخ شمسی معتبر وارد کنید تا فهرست مجاز حساب‌ها برای همان تاریخ دریافت شود.";
            UpdateCommandAvailability();
            return;
        }
        try
        {
            var authorized=await _session.Connection.ManualJournalApiClient.ListAuthorizedAccountsAsync(
                _session.AccessToken,selectedDate);
            AllowedAccounts.Clear();
            foreach(var account in authorized)AllowedAccounts.Add(account);
            if(AllowedAccounts.Count==0)
                AuthorizationNotice.Text="در این تاریخ حسابی با مجوز مستند و نسخه‌دار Manual ALLOW وجود ندارد. وضعیت ACTIVE حساب‌ها به‌تنهایی مجوز ثبت نیست؛ فعلاً سطر مالی ایجاد نمی‌شود.";
            else
                AuthorizationNotice.Text=$"{ToPersianDigits(AllowedAccounts.Count)} حساب برای ثبت دستی در این تاریخ از سرور تأیید شده است.";
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            AllowedAccounts.Clear();
            AuthorizationNotice.Text="فهرست مجاز حساب‌ها از سرور دریافت نشد؛ عملیات ثبت تا رفع خطا متوقف است.";
            StatusText.Text="خطا در دریافت حساب‌های مجاز: "+SafeFailure(exception);
        }
        UpdateCommandAvailability();
    }

    private async Task LoadJournalAsync(ManualJournalListItem selected)
    {
        if(_currentJournalId!=selected.JournalId)
        {
            _pendingCreate=null;
            _pendingUpdate=null;
            _pendingFinalize=null;
        }
        try
        {
            var response=await _session.Connection.ManualJournalApiClient.ReadAsync(_session.AccessToken,selected.JournalId);
            var document=response.Document;
            if(!document.TryGetProperty("journal",out var journal))
                throw new InvalidDataException("ساختار سند دریافتی معتبر نیست.");
            _loading=true;
            _currentJournalId=selected.JournalId;
            _currentVersion=journal.GetProperty("version").GetInt64();
            _currentStatus=journal.GetProperty("status").GetString();
            JournalDateBox.Text=FormatPersianDate(DateOnly.Parse(journal.GetProperty("journalDate").GetString()!,CultureInfo.InvariantCulture));
            DocumentReferenceBox.Text=journal.GetProperty("documentReference").GetString()??string.Empty;
            MemoBox.Text=journal.TryGetProperty("memo",out var memo)&&memo.ValueKind==JsonValueKind.String
                ?memo.GetString()??string.Empty:string.Empty;
            SelectJournalKind(journal.GetProperty("journalKind").GetString()??"MANUAL_JOURNAL");
            var periodId=journal.GetProperty("fiscalPeriodId").GetGuid();
            FiscalPeriodComboBox.SelectedItem=FiscalPeriods.FirstOrDefault(x=>x.Period.PeriodId==periodId);
            Lines.Clear();
            if(document.TryGetProperty("lines",out var lines)&&lines.ValueKind==JsonValueKind.Array)
            {
                foreach(var line in lines.EnumerateArray())
                {
                    string? dimensions=null;
                    if(line.TryGetProperty("dimensions",out var dimension)&&dimension.ValueKind==JsonValueKind.Object)
                        dimensions=dimension.GetRawText();
                    Lines.Add(new ManualJournalLineRow(
                        line.GetProperty("lineNumber").GetInt32(),
                        line.GetProperty("accountCode").GetString()??string.Empty,
                        line.GetProperty("debitIrr").GetInt64(),
                        line.GetProperty("creditIrr").GetInt64(),
                        dimensions));
                }
            }
            JournalStateText.Text=$"{_currentStatus} · نسخه {_currentVersion} · {selected.JournalId:D}";
            await ReloadAllowedAccountsAsync();
            StatusText.Text=_currentStatus=="FINALIZED"
                ?"سند نهایی‌شده فقط‌خواندنی است؛ تغییر اثر مالی از مسیر سند تصحیحی یا برگشت انجام می‌شود."
                :"پیش‌نویس انتخاب شده است؛ ویرایش فقط تا قبل از نهایی‌سازی ممکن است.";
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            ShowApiError("خواندن سند حسابداری",exception);
        }
        finally
        {
            _loading=false;
            UpdateCommandAvailability();
        }
    }

    private async Task CreateDraftAsync()
    {
        var requiredPermission=CurrentJournalKind=="REVERSAL"?"finance.voucher.reverse":"finance.voucher.create";
        if(!RequirePermission(requiredPermission))return;
        if(FiscalPeriodComboBox.SelectedItem is not FiscalPeriodChoice period)
        {
            StatusText.Text="ابتدا یک دورهٔ مالی باز انتخاب کنید.";
            return;
        }
        if(!TryParsePersianDate(JournalDateBox.Text,out var date))
        {
            StatusText.Text="تاریخ شمسی معتبر وارد کنید؛ نمونه: ۱۴۰۵/۰۹/۰۷.";
            return;
        }
        if(!period.AllowsPostingDate(date))
        {
            StatusText.Text="تاریخ سند خارج از بازهٔ دورهٔ انتخاب‌شده است.";
            return;
        }
        var kind=CurrentJournalKind;
        Guid? parent=null;
        if(kind is "CORRECTION" or "REVERSAL")
        {
            if(!Guid.TryParse(ParentJournalIdBox.Text.Trim(),out var value)||value==Guid.Empty)
            {
                StatusText.Text="برای تصحیح یا برگشت، شناسهٔ سند نهایی‌شدهٔ مبنا لازم است.";
                return;
            }
            parent=value;
        }
        if(_pendingCreate is null)
        {
            _pendingCreate=new ManualJournalCreateRequest(Guid.CreateVersion7(),Guid.CreateVersion7(),
                period.Period.OrganizationId,period.Period.PeriodId,date,kind,parent,
                DocumentReferenceBox.Text.Trim(),MemoBox.Text,"ایجاد پیش‌نویس سند دستی از رابط کاربری");
        }
        try
        {
            var response=await _session.Connection.ManualJournalApiClient.CreateAsync(_session.AccessToken,_pendingCreate);
            _pendingCreate=null;
            _currentJournalId=response.JournalId;
            _currentVersion=response.Version;
            _currentStatus="DRAFT";
            StatusText.Text=$"پیش‌نویس ایجاد شد؛ شناسه: {response.JournalId:D}";
            await ReloadAsync();
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            if(IsDefinitiveRejection(exception))_pendingCreate=null;
            ShowApiError("ایجاد پیش‌نویس",exception);
            StatusText.Text+=IsDefinitiveRejection(exception)
                ?" فرمان رد شد؛ پس از اصلاح داده‌ها فرمان تازه‌ای ساخته می‌شود."
                :" نتیجهٔ فرمان هنوز قطعی نیست؛ همان شناسه برای تطبیق رسید نگه داشته شد.";
        }
    }

    private async Task<bool> SaveDraftAsync()
    {
        if(CurrentJournalKind=="REVERSAL")
        {
            StatusText.Text="سطرهای سند برگشت مستقیماً از سند مبنا ساخته می‌شوند و قابل ویرایش دستی نیستند.";
            return false;
        }
        if(!RequirePermission("finance.voucher.create"))return false;
        if(_currentJournalId is not Guid journalId||_currentStatus!="DRAFT")
        {
            StatusText.Text="برای ذخیره، ابتدا یک پیش‌نویس ایجاد یا انتخاب کنید.";
            return false;
        }
        if(!TryParsePersianDate(JournalDateBox.Text,out var date))
        {
            StatusText.Text="تاریخ شمسی معتبر وارد کنید.";
            return false;
        }
        if(FiscalPeriodComboBox.SelectedItem is not FiscalPeriodChoice period||!period.AllowsPostingDate(date))
        {
            StatusText.Text="تاریخ باید داخل یک دورهٔ باز متعلق به فروشگاه باشد.";
            return false;
        }
        JournalLinesGrid.CommitEdit(DataGridEditingUnit.Cell,true);
        JournalLinesGrid.CommitEdit(DataGridEditingUnit.Row,true);
        try
        {
            var lines=Lines.Select(row=>new ManualJournalLineInput(
                row.AccountCode,row.DebitIrr,row.CreditIrr,ParseDimensions(row.DimensionsJson))).ToArray();
            if(_pendingUpdate is null)
                _pendingUpdate=new ManualJournalDraftUpdateRequest(Guid.CreateVersion7(),_currentVersion,date,
                    DocumentReferenceBox.Text.Trim(),MemoBox.Text,"ویرایش پیش‌نویس سند دستی از رابط کاربری",lines);
            var response=await _session.Connection.ManualJournalApiClient.UpdateDraftAsync(
                _session.AccessToken,journalId,_pendingUpdate);
            _pendingUpdate=null;
            _currentVersion=response.Version;
            StatusText.Text=$"پیش‌نویس ذخیره شد؛ نسخهٔ {_currentVersion}.";
            await ReloadAsync();
            return true;
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            if(IsDefinitiveRejection(exception))_pendingUpdate=null;
            ShowApiError("ذخیرهٔ پیش‌نویس",exception);
            StatusText.Text+=IsDefinitiveRejection(exception)
                ?" فرمان رد شد؛ داده‌ها را اصلاح یا سند را بازخوانی کنید."
                :" نتیجهٔ فرمان نامشخص است؛ همان شناسه تا تطبیق رسید حفظ شد و ویرایش موقتاً قفل است.";
            UpdateCommandAvailability();
            return false;
        }
    }

    private async Task FinalizeAsync()
    {
        var requiredPermission=CurrentJournalKind=="REVERSAL"?"finance.voucher.reverse":"finance.voucher.post";
        if(!RequirePermission(requiredPermission))return;
        if(_currentJournalId is not Guid journalId||_currentStatus!="DRAFT")
        {
            StatusText.Text="فقط پیش‌نویس قابل نهایی‌سازی است.";
            return;
        }

        // Persist the visible editor state before the first Finalize command. If a
        // previous Finalize response was lost, retry that exact command/receipt without
        // issuing a new Draft update that would advance its expected version.
        if(_pendingFinalize is null)
        {
            if(CurrentJournalKind!="REVERSAL")
            {
                if(!await SaveDraftAsync())return;
                if(_currentJournalId!=journalId||_currentStatus!="DRAFT")return;
            }
            _pendingFinalize=new ManualJournalFinalizeRequest(Guid.CreateVersion7(),_currentVersion,
                CurrentJournalKind=="REVERSAL"
                    ?"برگشت سند حسابداری از رابط کاربری"
                    :"نهایی‌سازی سند دستی از رابط کاربری");
        }
        try
        {
            var response=await _session.Connection.ManualJournalApiClient.FinalizeAsync(
                _session.AccessToken,journalId,_pendingFinalize);
            _pendingFinalize=null;
            _currentVersion=response.Version;
            _currentStatus="FINALIZED";
            StatusText.Text=$"سند با موفقیت نهایی شد؛ نسخهٔ {_currentVersion}.";
            await ReloadAsync();
        }
        catch(Exception exception) when(IsExpectedApiFailure(exception))
        {
            if(IsDefinitiveRejection(exception))_pendingFinalize=null;
            ShowApiError("نهایی‌سازی سند",exception);
            StatusText.Text+=IsDefinitiveRejection(exception)
                ?" فرمان رد شد؛ وضعیت سند را بازخوانی کنید."
                :" نتیجهٔ نهایی‌سازی نامشخص است؛ همان شناسه تا تطبیق رسید نگه داشته شد.";
            UpdateCommandAvailability();
        }
    }

    private void ClearEditor()
    {
        _currentJournalId=null;
        _currentVersion=0;
        _currentStatus=null;
        Lines.Clear();
        DocumentReferenceBox.Clear();
        ParentJournalIdBox.Clear();
        MemoBox.Clear();
        JournalStateText.Text="سندی انتخاب نشده";
    }

    private void UpdateCommandAvailability()
    {
        var live=_session.IsUsable;
        var canCreate=live&&_session.HasPermission("finance.voucher.create");
        var canReverse=live&&_session.HasPermission("finance.voucher.reverse");
        var canCreateCurrent=CurrentJournalKind=="REVERSAL"?canReverse:canCreate;
        var canPost=live&&_session.HasPermission("finance.voucher.post");
        var dateValid=TryParsePersianDate(JournalDateBox.Text,out _);
        var periodOpen=FiscalPeriodComboBox.SelectedItem is FiscalPeriodChoice choice&&choice.Period.Status=="Open";
        var isDraft=_currentStatus=="DRAFT";
        var isSelected=_currentJournalId is not null;
        CreateDraftButton.IsEnabled=canCreateCurrent&&periodOpen&&dateValid&&!isSelected;
        var pendingCreate=_pendingCreate is not null;
        var pendingUpdate=_pendingUpdate is not null;
        var pendingFinalize=_pendingFinalize is not null;
        AddLineButton.IsEnabled=canCreate&&isDraft&&CurrentJournalKind!="REVERSAL"&&AllowedAccounts.Count>0&&!pendingUpdate&&!pendingFinalize;
        RemoveLineButton.IsEnabled=canCreate&&isDraft&&CurrentJournalKind!="REVERSAL"&&JournalLinesGrid.SelectedItem is not null&&!pendingUpdate&&!pendingFinalize;
        SaveDraftButton.IsEnabled=canCreate&&isDraft&&CurrentJournalKind!="REVERSAL"&&!pendingFinalize;
        var canFinalizeCurrent=CurrentJournalKind=="REVERSAL"?canReverse:canPost;
        FinalizeButton.IsEnabled=canFinalizeCurrent&&isDraft&&!pendingUpdate&&
            (pendingFinalize||HasBalancedLines());
        var readOnly=!isDraft&&isSelected;
        var editorEnabled=(!isSelected||isDraft)&&!pendingCreate&&!pendingUpdate&&!pendingFinalize;
        NewJournalButton.IsEnabled=live&&!pendingCreate&&!pendingUpdate&&!pendingFinalize;
        if(!isSelected&&_pendingCreate is not null)NewJournalButton.IsEnabled=false;
        JournalDateBox.IsEnabled=editorEnabled;
        DocumentReferenceBox.IsEnabled=editorEnabled;
        ParentJournalIdBox.IsEnabled=editorEnabled && CurrentJournalKind is ("CORRECTION" or "REVERSAL");
        MemoBox.IsEnabled=editorEnabled;
        JournalKindComboBox.IsEnabled=!isSelected&&!pendingCreate;
        FiscalPeriodComboBox.IsEnabled=editorEnabled;
        JournalLinesGrid.IsReadOnly=readOnly||!canCreate||AllowedAccounts.Count==0||
            CurrentJournalKind=="REVERSAL"||pendingCreate||pendingUpdate||pendingFinalize;
    }

    private bool HasBalancedLines()
    {
        if(Lines.Count<2)return false;
        BigInteger debits=BigInteger.Zero;
        BigInteger credits=BigInteger.Zero;
        foreach(var line in Lines)
        {
            if(line.DebitIrr<0||line.CreditIrr<0||
               (line.DebitIrr>0)==(line.CreditIrr>0))return false;
            if(CurrentJournalKind!="REVERSAL")
            {
                var account=AllowedAccounts.FirstOrDefault(x=>x.AccountCode==line.AccountCode);
                if(account is null)return false;
                if(account.NormalBalance=="DEBIT"&&line.DebitIrr<=0)return false;
                if(account.NormalBalance=="CREDIT"&&line.CreditIrr<=0)return false;
            }
            debits+=line.DebitIrr;
            credits+=line.CreditIrr;
        }
        return debits>0&&credits>0&&debits==credits&&debits<=long.MaxValue;
    }

    private bool RequireLiveSession()
    {
        if(_session.IsUsable)return true;
        StatusText.Text="نشست کاربری منقضی یا لغو شده است؛ دوباره وارد شوید.";
        UpdateCommandAvailability();
        return false;
    }

    private bool RequirePermission(string permission)
    {
        if(!_session.IsUsable)
        {
            StatusText.Text="نشست کاربری معتبر نیست؛ دوباره وارد شوید.";
            return false;
        }
        if(_session.HasPermission(permission))return true;
        StatusText.Text="مجوز لازم برای این عملیات در نشست جاری وجود ندارد.";
        return false;
    }

    private void ShowApiError(string title,Exception exception) =>
        StatusText.Text=title+" ناموفق بود: "+SafeFailure(exception);

    private static bool IsDefinitiveRejection(Exception exception) =>
        exception is ApiClientException api &&
            (int)api.StatusCode >= 400 && (int)api.StatusCode < 500
        || exception is ArgumentException or InvalidOperationException;

    private static bool IsExpectedApiFailure(Exception exception) =>
        exception is ApiClientException or HttpRequestException or TaskCanceledException or
            InvalidDataException or ArgumentException or InvalidOperationException or JsonException;

    private static string SafeFailure(Exception exception) => exception switch
    {
        ApiClientException api=>$"پاسخ سرور {(int)api.StatusCode}",
        TaskCanceledException=>"مهلت ارتباط با سرور پایان یافت",
        HttpRequestException=>"ارتباط با سرور برقرار نشد",
        InvalidDataException=>"پاسخ سرور با قرارداد حسابداری سازگار نیست",
        ArgumentException or InvalidOperationException=>exception.Message,
        JsonException=>"ساختار JSON نامعتبر است",
        _=>"خطای موقت سرویس"
    };

    private static string ReasonTextFor(string action) => action;

    private string CurrentJournalKind =>
        (JournalKindComboBox.SelectedItem as ComboBoxItem)?.Tag?.ToString()??"MANUAL_JOURNAL";

    private void SelectJournalKind(string kind)
    {
        var item=JournalKindComboBox.Items.OfType<ComboBoxItem>()
            .FirstOrDefault(candidate=>string.Equals(candidate.Tag?.ToString(),kind,StringComparison.Ordinal));
        JournalKindComboBox.SelectedItem=item??JournalKindComboBox.Items[0];
    }

    private void RenumberLines()
    {
        for(var index=0;index<Lines.Count;index++)Lines[index].LineNumber=index+1;
    }

    private static JsonElement? ParseDimensions(string? json)
    {
        if(string.IsNullOrWhiteSpace(json))return null;
        using var document=JsonDocument.Parse(json);
        if(document.RootElement.ValueKind!=JsonValueKind.Object)
            throw new ArgumentException("ابعاد سطر باید یک شیء JSON معتبر باشد.");
        return document.RootElement.Clone();
    }

    private bool TryParsePersianDate(string? text,out DateOnly date)
    {
        date=default;
        if(string.IsNullOrWhiteSpace(text))return false;
        var normalized=NormalizeDigits(text.Trim()).Replace('-','/').Replace('.','/');
        var parts=normalized.Split('/');
        if(parts.Length!=3||
           !int.TryParse(parts[0],NumberStyles.None,CultureInfo.InvariantCulture,out var year)||
           !int.TryParse(parts[1],NumberStyles.None,CultureInfo.InvariantCulture,out var month)||
           !int.TryParse(parts[2],NumberStyles.None,CultureInfo.InvariantCulture,out var day))
            return false;
        try
        {
            var value=_persianCalendar.ToDateTime(year,month,day,0,0,0,0);
            date=DateOnly.FromDateTime(value);
            return true;
        }
        catch(ArgumentOutOfRangeException){return false;}
    }

    private string FormatPersianDate(DateOnly date)
    {
        var value=date.ToDateTime(TimeOnly.MinValue);
        return $"{ToPersianDigits(_persianCalendar.GetYear(value))}/{ToPersianDigits(_persianCalendar.GetMonth(value).ToString("00",CultureInfo.InvariantCulture))}/{ToPersianDigits(_persianCalendar.GetDayOfMonth(value).ToString("00",CultureInfo.InvariantCulture))}";
    }

    private string BuildPeriodLabel(FiscalPeriodDto period) =>
        $"{FormatPersianDate(period.StartsOn)} تا {FormatPersianDate(period.EndsOn)} · {period.Status} · v{ToPersianDigits(period.Version)}";

    private static string NormalizeDigits(string value)
    {
        const string persian="۰۱۲۳۴۵۶۷۸۹";
        const string arabic="٠١٢٣٤٥٦٧٨٩";
        var characters=value.ToCharArray();
        for(var i=0;i<characters.Length;i++)
        {
            var p=persian.IndexOf(characters[i]);
            if(p>=0){characters[i]=(char)('0'+p);continue;}
            var a=arabic.IndexOf(characters[i]);
            if(a>=0)characters[i]=(char)('0'+a);
        }
        return new string(characters);
    }

    private static string ToPersianDigits(long value) =>
        ToPersianDigits(value.ToString(CultureInfo.InvariantCulture));

    private static string ToPersianDigits(string value)
    {
        const string western="0123456789";
        const string persian="۰۱۲۳۴۵۶۷۸۹";
        return new string(value.Select(ch=>
        {
            var index=western.IndexOf(ch);
            return index>=0?persian[index]:ch;
        }).ToArray());
    }
}

public sealed record FiscalPeriodChoice(FiscalPeriodDto Period,string Label)
{
    public bool AllowsPostingDate(DateOnly date) =>
        Period.Status=="Open"&&date>=Period.StartsOn&&date<=Period.EndsOn;
}

public sealed class ManualJournalLineRow
{
    public ManualJournalLineRow(int lineNumber,string accountCode="",long debitIrr=0,long creditIrr=0,string? dimensionsJson=null)
    {
        LineNumber=lineNumber;AccountCode=accountCode;DebitIrr=debitIrr;CreditIrr=creditIrr;DimensionsJson=dimensionsJson;
    }
    public int LineNumber {get;set;}
    public string AccountCode {get;set;}
    public long DebitIrr {get;set;}
    public long CreditIrr {get;set;}
    public string? DimensionsJson {get;set;}
}

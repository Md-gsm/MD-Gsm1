using System;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class InitialFiscalPeriodInputTests
{
    [Fact]
    public void Derives_an_inclusive_period_from_a_common_jalali_year()
    {
        var input = InitialFiscalPeriodInput.CreateFromPersianYear(1405);

        Assert.Equal(1405, input.JalaliYear);
        Assert.Equal(new DateOnly(2026, 3, 21), input.StartsOn);
        Assert.Equal(new DateOnly(2027, 3, 20), input.EndsOn);
        Assert.Equal(InitialFiscalCalendarMode.Persian, input.CalendarMode);
        Assert.Equal(365, input.EndsOn.DayNumber - input.StartsOn.DayNumber + 1);
    }

    [Fact]
    public void Derives_esfand_thirtieth_for_a_persian_leap_year()
    {
        var input = InitialFiscalPeriodInput.CreateFromPersianYear(1403);

        Assert.Equal(new DateOnly(2024, 3, 20), input.StartsOn);
        Assert.Equal(new DateOnly(2025, 3, 20), input.EndsOn);
        Assert.Equal(366, input.EndsOn.DayNumber - input.StartsOn.DayNumber + 1);
    }

    [Fact]
    public void Rejects_invalid_or_default_fiscal_year_values()
    {
        Assert.Throws<ArgumentOutOfRangeException>(() => PersianFiscalYearInput.Create(0));
        Assert.Throws<ArgumentOutOfRangeException>(() => PersianFiscalYearInput.Create(-1));
        Assert.Throws<ArgumentOutOfRangeException>(() => PersianFiscalYearInput.Create(10000));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            InitialFiscalPeriodInput.Create(default));
    }

    [Fact]
    public void Derives_the_non_leap_fiscal_year_and_preserves_the_nowruz_boundary()
    {
        var beforeNowruz = PersianFiscalYearInput.FromLocalDate(new DateOnly(2025, 3, 20));
        var onNowruz = PersianFiscalYearInput.FromLocalDate(new DateOnly(2025, 3, 21));
        var period = InitialFiscalPeriodInput.Create(onNowruz);

        Assert.Equal(1403, beforeNowruz.Year);
        Assert.Equal(1404, onNowruz.Year);
        Assert.Equal(new DateOnly(2025, 3, 21), period.StartsOn);
        Assert.Equal(new DateOnly(2026, 3, 20), period.EndsOn);
        Assert.Equal(365, period.EndsOn.DayNumber - period.StartsOn.DayNumber + 1);
    }

    [Fact]
    public void Captures_current_jalali_year_from_an_explicit_local_date()
    {
        var beforeNowruz = PersianFiscalYearInput.FromLocalDate(new DateOnly(2026, 3, 20));
        var onNowruz = PersianFiscalYearInput.FromLocalDate(new DateOnly(2026, 3, 21));

        Assert.Equal(1404, beforeNowruz.Year);
        Assert.Equal(1405, onNowruz.Year);
    }

    [Fact]
    public void Does_not_change_the_selected_year_when_the_reference_date_changes()
    {
        var selected = PersianFiscalYearInput.FromLocalDate(new DateOnly(2026, 3, 20));

        var period = InitialFiscalPeriodInput.Create(selected);

        Assert.Equal(1404, period.JalaliYear);
        Assert.Equal(new DateOnly(2025, 3, 21), period.StartsOn);
        Assert.Equal(new DateOnly(2026, 3, 20), period.EndsOn);
    }
}

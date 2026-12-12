using System;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class PersianCalendarDateConverterTests
{
    [Fact]
    public void Converts_an_explicit_persian_year_start_without_using_the_machine_clock()
    {
        var start = PersianCalendarDateInput.Create(1405, 1, 1);
        var end = PersianCalendarDateInput.Create(1405, 12, 29);

        var input = InitialFiscalPeriodInput.CreateFromPersianDates(
            start, end, "سال مالی ۱۴۰۵", "FY-1405");

        Assert.Equal(new DateOnly(2026, 3, 21), input.StartsOn);
        Assert.Equal(new DateOnly(2027, 3, 20), input.EndsOn);
        Assert.Equal(InitialFiscalCalendarMode.Persian, input.CalendarMode);
    }

    [Fact]
    public void Accepts_a_valid_leap_day_in_the_persian_calendar()
    {
        var date = PersianCalendarDateInput.Create(1403, 12, 30);

        Assert.Equal(
            new DateOnly(2025, 3, 20),
            PersianCalendarDateConverter.ToDateOnly(date));
    }

    [Fact]
    public void Rejects_invalid_jalali_month_day_and_year_values()
    {
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            PersianCalendarDateInput.Create(0, 1, 1));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            PersianCalendarDateInput.Create(1405, 13, 1));
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            PersianCalendarDateInput.Create(1405, 1, 0));

        var invalidLeapDay = PersianCalendarDateInput.Create(1405, 12, 30);
        Assert.Throws<ArgumentOutOfRangeException>(() =>
            PersianCalendarDateConverter.ToDateOnly(invalidLeapDay));
    }

    [Fact]
    public void Rejects_a_reversed_persian_fiscal_period_after_conversion()
    {
        var startsOn = PersianCalendarDateInput.Create(1405, 2, 1);
        var endsOn = PersianCalendarDateInput.Create(1405, 1, 31);

        Assert.Throws<ArgumentException>(() =>
            InitialFiscalPeriodInput.CreateFromPersianDates(
                startsOn, endsOn, "سال مالی", "FY-1405"));
    }

    [Fact]
    public void Persian_date_input_is_a_calendar_date_not_a_local_timestamp()
    {
        var date = PersianCalendarDateInput.Create(1405, 1, 1);
        var converted = PersianCalendarDateConverter.ToDateOnly(date);

        Assert.Equal(new DateOnly(2026, 3, 21), converted);
        Assert.IsType<DateOnly>(converted);
    }
}

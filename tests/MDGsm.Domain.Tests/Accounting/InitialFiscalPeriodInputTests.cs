using System;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class InitialFiscalPeriodInputTests
{
    [Fact]
    public void Requires_explicit_dates_label_code_and_persian_calendar()
    {
        var input = InitialFiscalPeriodInput.Create(
            new DateOnly(2026, 3, 21),
            new DateOnly(2027, 3, 20),
            "  سال مالی ۱۴۰۵  ",
            "  FY-1405  ",
            InitialFiscalCalendarMode.Persian);

        Assert.Equal(new DateOnly(2026, 3, 21), input.StartsOn);
        Assert.Equal(new DateOnly(2027, 3, 20), input.EndsOn);
        Assert.Equal("سال مالی ۱۴۰۵", input.Label);
        Assert.Equal("FY-1405", input.Code);
        Assert.Equal(InitialFiscalCalendarMode.Persian, input.CalendarMode);
    }

    [Fact]
    public void Rejects_missing_or_reversed_dates()
    {
        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            default, new DateOnly(2027, 3, 20), "FY", "FY-1", InitialFiscalCalendarMode.Persian));
        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            new DateOnly(2027, 3, 20), new DateOnly(2026, 3, 21), "FY", "FY-1", InitialFiscalCalendarMode.Persian));
    }

    [Fact]
    public void Rejects_missing_label_or_code_and_unknown_calendar()
    {
        var start = new DateOnly(2026, 3, 21);
        var end = new DateOnly(2027, 3, 20);
        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            start, end, " ", "FY-1", InitialFiscalCalendarMode.Persian));
        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            start, end, "FY", " ", InitialFiscalCalendarMode.Persian));
        Assert.Throws<ArgumentOutOfRangeException>(() => InitialFiscalPeriodInput.Create(
            start, end, "FY", "FY-1", (InitialFiscalCalendarMode)99));
    }

    [Fact]
    public void Does_not_infer_dates_or_label_from_the_machine_clock()
    {
        var start = new DateOnly(2025, 3, 21);
        var end = new DateOnly(2026, 3, 20);
        var input = InitialFiscalPeriodInput.Create(
            start, end, "سال مالی ۱۴۰۴", "FY-1404", InitialFiscalCalendarMode.Persian);

        Assert.Equal(start, input.StartsOn);
        Assert.Equal(end, input.EndsOn);
    }
}

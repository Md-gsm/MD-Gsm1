using System;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class InitialFiscalPeriodInputTests
{
    [Fact]
    public void Requires_explicit_dates_and_an_accepted_calendar_mode()
    {
        var input = InitialFiscalPeriodInput.Create(
            new DateOnly(2026, 3, 21),
            new DateOnly(2027, 3, 20),
            InitialFiscalCalendarMode.Persian);

        Assert.Equal(new DateOnly(2026, 3, 21), input.StartsOn);
        Assert.Equal(new DateOnly(2027, 3, 20), input.EndsOn);
        Assert.Equal(InitialFiscalCalendarMode.Persian, input.CalendarMode);

        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            default, new DateOnly(2027, 3, 20), InitialFiscalCalendarMode.Persian));
        Assert.Throws<ArgumentException>(() => InitialFiscalPeriodInput.Create(
            new DateOnly(2027, 3, 20), new DateOnly(2026, 3, 21), InitialFiscalCalendarMode.Persian));
        Assert.Throws<ArgumentOutOfRangeException>(() => InitialFiscalPeriodInput.Create(
            new DateOnly(2026, 3, 21), new DateOnly(2027, 3, 20), (InitialFiscalCalendarMode)99));
    }

    [Fact]
    public void Does_not_infer_dates_from_the_machine_clock()
    {
        var startsOn = new DateOnly(2025, 3, 21);
        var endsOn = new DateOnly(2026, 3, 20);

        var input = InitialFiscalPeriodInput.Create(
            startsOn, endsOn, InitialFiscalCalendarMode.Persian);

        Assert.Equal(startsOn, input.StartsOn);
        Assert.Equal(endsOn, input.EndsOn);
    }
}

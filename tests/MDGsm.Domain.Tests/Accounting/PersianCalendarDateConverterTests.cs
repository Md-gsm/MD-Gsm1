using System;
using MDGsm.Accounting.Application;
using Xunit;

namespace MDGsm.Domain.Tests.Accounting;

public sealed class PersianCalendarDateConverterTests
{
    [Fact]
    public void Converts_an_explicit_persian_date_to_a_date_only_value()
    {
        var date = PersianCalendarDateInput.Create(1405, 1, 1);

        Assert.Equal(
            new DateOnly(2026, 3, 21),
            PersianCalendarDateConverter.ToDateOnly(date));
    }

    [Fact]
    public void Accepts_a_valid_persian_leap_day()
    {
        var date = PersianCalendarDateInput.Create(1403, 12, 30);

        Assert.Equal(
            new DateOnly(2025, 3, 20),
            PersianCalendarDateConverter.ToDateOnly(date));
    }

    [Fact]
    public void Rejects_invalid_jalali_components_and_non_leap_day()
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
}

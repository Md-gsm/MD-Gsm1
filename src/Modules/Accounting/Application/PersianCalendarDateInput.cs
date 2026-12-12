using System;
using System.Globalization;

namespace MDGsm.Accounting.Application;

/// <summary>
/// An explicit Jalali calendar date entered by the user. This value contains
/// no time or timezone and is never initialized from the machine clock.
/// </summary>
public readonly record struct PersianCalendarDateInput
{
    private PersianCalendarDateInput(int year, int month, int day)
    {
        Year = year;
        Month = month;
        Day = day;
    }

    public int Year { get; }
    public int Month { get; }
    public int Day { get; }

    public static PersianCalendarDateInput Create(int year, int month, int day)
    {
        if (year <= 0)
            throw new ArgumentOutOfRangeException(nameof(year));
        if (month is < 1 or > 12)
            throw new ArgumentOutOfRangeException(nameof(month));
        if (day is < 1 or > 31)
            throw new ArgumentOutOfRangeException(nameof(day));

        return new PersianCalendarDateInput(year, month, day);
    }
}

/// <summary>
/// Converts an explicitly entered Persian-calendar date to the Gregorian
/// DateOnly storage representation using the runtime's PersianCalendar rules.
/// No local culture, current date, timezone or wall-clock inference is used.
/// </summary>
public static class PersianCalendarDateConverter
{
    public static DateOnly ToDateOnly(PersianCalendarDateInput input)
    {
        var calendar = new PersianCalendar();
        var converted = calendar.ToDateTime(
            input.Year,
            input.Month,
            input.Day,
            hour: 0,
            minute: 0,
            second: 0,
            millisecond: 0);

        return DateOnly.FromDateTime(converted);
    }
}

using System;
using System.Globalization;

namespace MDGsm.Accounting.Application;

/// <summary>
/// A single, explicitly selected Jalali fiscal year. This type deliberately
/// does not read the system clock: the Wizard supplies its captured local date
/// when it needs to initialize the current-year default.
/// </summary>
public readonly record struct PersianFiscalYearInput
{
    private PersianFiscalYearInput(int year) => Year = year;

    public int Year { get; }

    public static PersianFiscalYearInput Create(int year)
    {
        if (year <= 0)
            throw new ArgumentOutOfRangeException(nameof(year), "Jalali fiscal year must be positive.");

        // GetDaysInMonth validates the year against the supported PersianCalendar range.
        _ = new PersianCalendar().GetDaysInMonth(year, 12);
        return new PersianFiscalYearInput(year);
    }

    /// <summary>
    /// Resolves the Jalali year for an explicitly captured local calendar date.
    /// Call once when the Wizard form is first displayed and retain the result.
    /// </summary>
    public static PersianFiscalYearInput FromLocalDate(DateOnly localDate)
    {
        if (localDate == default)
            throw new ArgumentException("A captured local date is required.", nameof(localDate));

        var dateTime = localDate.ToDateTime(TimeOnly.MinValue);
        var year = new PersianCalendar().GetYear(dateTime);
        return Create(year);
    }
}

using System;
using System.Globalization;

namespace MDGsm.Accounting.Application;

/// <summary>
/// First-run Accounting period input derived from one explicitly selected
/// Jalali fiscal year. The user does not enter separate dates, labels or codes.
/// </summary>
public sealed record InitialFiscalPeriodInput
{
    private InitialFiscalPeriodInput(
        int jalaliYear,
        DateOnly startsOn,
        DateOnly endsOn)
    {
        JalaliYear = jalaliYear;
        StartsOn = startsOn;
        EndsOn = endsOn;
        CalendarMode = InitialFiscalCalendarMode.Persian;
    }

    public int JalaliYear { get; }
    public DateOnly StartsOn { get; }
    public DateOnly EndsOn { get; }
    public InitialFiscalCalendarMode CalendarMode { get; }

    /// <summary>
    /// Creates an inclusive Gregorian DateOnly range from the selected
    /// Jalali year. PersianCalendar determines the final valid day of Esfand.
    /// </summary>
    public static InitialFiscalPeriodInput Create(PersianFiscalYearInput fiscalYear)
    {
        // Revalidate because default(PersianFiscalYearInput) can bypass its factory.
        var validatedYear = PersianFiscalYearInput.Create(fiscalYear.Year);
        var calendar = new PersianCalendar();

        var startsOn = DateOnly.FromDateTime(calendar.ToDateTime(
            validatedYear.Year, 1, 1, 0, 0, 0, 0));

        var finalDayOfYear = calendar.GetDaysInMonth(validatedYear.Year, 12);
        var endsOn = DateOnly.FromDateTime(calendar.ToDateTime(
            validatedYear.Year, 12, finalDayOfYear, 0, 0, 0, 0));

        if (startsOn > endsOn)
            throw new InvalidOperationException("The selected Jalali fiscal year produced an invalid date range.");

        return new InitialFiscalPeriodInput(validatedYear.Year, startsOn, endsOn);
    }

    public static InitialFiscalPeriodInput CreateFromPersianYear(int jalaliYear) =>
        Create(PersianFiscalYearInput.Create(jalaliYear));
}

/// <summary>The accepted first-run calendar mode.</summary>
public enum InitialFiscalCalendarMode
{
    Persian = 1
}

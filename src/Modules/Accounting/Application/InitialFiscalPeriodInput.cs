using System;

namespace MDGsm.Accounting.Application;

/// <summary>
/// Explicit first-run FiscalPeriod date input. The current Accounting Domain
/// and physical contract own PeriodId, StartsOn, EndsOn and status; this input
/// deliberately does not collect a label/code that has no accepted persistence field.
/// Dates are never inferred from the machine clock.
/// </summary>
public sealed record InitialFiscalPeriodInput
{
    private InitialFiscalPeriodInput(
        DateOnly startsOn,
        DateOnly endsOn,
        InitialFiscalCalendarMode calendarMode)
    {
        StartsOn = startsOn;
        EndsOn = endsOn;
        CalendarMode = calendarMode;
    }

    public DateOnly StartsOn { get; }
    public DateOnly EndsOn { get; }
    public InitialFiscalCalendarMode CalendarMode { get; }

    public static InitialFiscalPeriodInput Create(
        DateOnly startsOn,
        DateOnly endsOn,
        InitialFiscalCalendarMode calendarMode)
    {
        if (startsOn == default || endsOn == default)
            throw new ArgumentException("Explicit fiscal-period start and end dates are required.");
        if (startsOn > endsOn)
            throw new ArgumentException("Fiscal-period start date must not be after its end date.");
        if (!Enum.IsDefined(calendarMode))
            throw new ArgumentOutOfRangeException(nameof(calendarMode));

        return new InitialFiscalPeriodInput(startsOn, endsOn, calendarMode);
    }

    /// <summary>
    /// Converts the explicit Jalali start/end dates and then validates the same
    /// Gregorian DateOnly range used by the Accounting Domain.
    /// </summary>
    public static InitialFiscalPeriodInput CreateFromPersianDates(
        PersianCalendarDateInput startsOn,
        PersianCalendarDateInput endsOn) =>
        Create(
            PersianCalendarDateConverter.ToDateOnly(startsOn),
            PersianCalendarDateConverter.ToDateOnly(endsOn),
            InitialFiscalCalendarMode.Persian);
}

/// <summary>The accepted first-run calendar mode.</summary>
public enum InitialFiscalCalendarMode
{
    Persian = 1
}

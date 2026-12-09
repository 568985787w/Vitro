// GRGraphicIcon: macOS "graphic icons" (System Settings panes and the like), which IconServices draws at run time from a
// recipe in a type declaration (UTTypeIcons → ISGraphicIconConfiguration: ISSymbolName, ISEnclosureColor, ISSymbolColor,
// ISRenderingMode, ISSymbolVariant). Reads back the Icon Composer layer stack the system builds for each appearance, and
// the system's own render of it. Measured on macOS 27.2 (IconFoundation, IconServices, CoreUI, IconRendering).
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, GRGraphicAppearance) {
    GRGraphicAppearanceLight = 0,
    GRGraphicAppearanceDark = 1,
    GRGraphicAppearanceClearLight = 2,
    GRGraphicAppearanceClearDark = 3,
    GRGraphicAppearanceTintedLight = 4,   // Clear's variant with a tint colour (see +setTintColor:)
    GRGraphicAppearanceTintedDark = 5,
};

/// Whether an appearance is dark, Clear or Tinted (Clear and Tinted are IconServices' appearance variant 2; Tinted adds
/// a tint colour, measured: without one it draws Clear).
static inline BOOL GRAppearanceIsDark(GRGraphicAppearance a) { return a == GRGraphicAppearanceDark || a == GRGraphicAppearanceClearDark || a == GRGraphicAppearanceTintedDark; }
static inline BOOL GRAppearanceIsMono(GRGraphicAppearance a) { return a >= GRGraphicAppearanceClearLight; }
static inline BOOL GRAppearanceIsTinted(GRGraphicAppearance a) { return a == GRGraphicAppearanceTintedLight || a == GRGraphicAppearanceTintedDark; }

@interface GRGraphicIcon : NSObject
/// nil when the private classes this needs are missing; otherwise a message for the user.
+ (nullable NSString *)loadProblem;
/// The colour the Tinted appearances use (the icon browser passes the editor's tint); nil: white.
+ (void)setTintColor:(nullable CGColorRef)color;
+ (nullable CGColorRef)tintColor CF_RETURNS_NOT_RETAINED;
/// The recipe (an ISGraphicIconConfiguration dictionary) for one appearance, at `points` (the system draws 512 pt
/// at 2×): the stack in GRCatalog's format (`GRStackDictionary`), the system's render, and for a symbol drawn in one
/// colour its outline: `symbolPath` (CGPath, y up, in the layer bitmap's pixels) next to the layer's `image`.
/// nil and `error` when the system cannot draw it.
+ (nullable NSDictionary *)stackForRecipe:(NSDictionary *)recipe appearance:(GRGraphicAppearance)appearance
                                   points:(CGFloat)points render:(CGImageRef _Nullable * _Nullable)render
                                    error:(NSError **)error;
/// Calendar's dated icon for `date`, as the Dock shows it: CalendarUIKit's -[ISIcon initWithDate:calendar:format:] (the
/// Calendar dock tile plug-in's), with the weekday (format 0) or the month (1) above the day, in the language of
/// `localeIdentifier` (nil: the system's). Returns the stack it hands IconRendering for `appearance` (GRCatalog's format:
/// the base's system-light / system-dark background, then a group per line of text, each a 1024 px bitmap) and the
/// system's render. nil and `error` when it cannot be drawn.
+ (nullable NSDictionary *)stackForDate:(NSDate *)date locale:(nullable NSString *)localeIdentifier format:(NSInteger)format
                             appearance:(GRGraphicAppearance)appearance points:(CGFloat)points
                                 render:(CGImageRef _Nullable * _Nullable)render error:(NSError **)error;
/// Clock's icon with its hands at the angles given (radians clockwise from 12), as the Dock shows it: the Clock dock tile
/// plug-in's hands (-[ClockDockTile getLayerGroupOfHand:withAngle:]: a 1024 px bitmap per hand, rotated, in a group of
/// its own) over the dial of `com.apple.application-icon.clock.base` (`numerals` "arab" or "deva" for its Arabic-Indic
/// or Devanagari dial, nil for the Latin one), drawn by IconServices' ISLayeredIcon. Returns the stack it hands
/// IconRendering for `appearance` (GRCatalog's format: the background, the dial's group, the hour hand's, the minute
/// hand's) and the system's render. nil and `error` when it cannot be drawn.
+ (nullable NSDictionary *)stackForClockHour:(double)hourAngle minute:(double)minuteAngle numerals:(nullable NSString *)numerals
                                  appearance:(GRGraphicAppearance)appearance points:(CGFloat)points
                                      render:(CGImageRef _Nullable * _Nullable)render error:(NSError **)error;
/// IconServices' own render of a type's icon (ISTypeIcon) for one appearance, at `points` drawn at 2×: for the types
/// whose UTTypeIconName names an Icon Composer layer stack in their bundle's catalog. NULL when it cannot draw it.
+ (nullable CGImageRef)renderType:(NSString *)type appearance:(GRGraphicAppearance)appearance points:(CGFloat)points CF_RETURNS_RETAINED;

/// IconServices' render of an app's icon (ISIcon for the bundle at `url`) at `points` drawn at 2×, left to right or as in a
/// right-to-left language (the descriptor's languageDirection 1 or 2, which it reports as layoutDirection 5 or 4: the
/// Flippable layers mirrored, measured). NULL when it cannot draw it.
+ (nullable CGImageRef)renderApp:(NSURL *)url appearance:(GRGraphicAppearance)appearance rightToLeft:(BOOL)rightToLeft
                          points:(CGFloat)points CF_RETURNS_RETAINED;
@end

NS_ASSUME_NONNULL_END

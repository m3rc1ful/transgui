{*************************************************************************************
  This file is part of Transmission Remote GUI.
  Copyright (c) 2008-2019 by Yury Sidorov and Transmission Remote GUI working group.

  Transmission Remote GUI is free software; you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation; either version 2 of the License, or
  (at your option) any later version.

  Transmission Remote GUI is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with Transmission Remote GUI; if not, write to the Free Software
  Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA  02110-1301  USA
*************************************************************************************}

{ The parts of the macOS look that the LCL has no controls for: the native window
  toolbar, SF Symbols, system colors that follow dark mode and rounded shapes.
  Only used with the Cocoa widgetset. }

unit MacOSUI;

{$mode objfpc}{$H+}
{$modeswitch objectivec2}
{$modeswitch cblocks}

interface

uses
  Classes, SysUtils, Types, Forms, Controls, Graphics, ActnList, Menus, ImgList, ExtCtrls, ComCtrls;

type
  TMacColor = (mcAccent, mcFinished, mcTrack, mcSelection, mcSidebarSelection,
    mcAlternateRow, mcSeparator, mcSecondaryText, mcSidebar);

  TMacSearchEvent = procedure(const AText: string) of object;

// Identifiers for MacSetToolbarAction
const
  mtSidebar   = 'sidebar';
  mtAdd       = 'addTorrent';
  mtAddLink   = 'addLink';
  mtStart     = 'start';
  mtStop      = 'stop';
  mtRemove    = 'remove';
  mtMoveUp    = 'moveUp';
  mtMoveDown  = 'moveDown';
  mtAltSpeed  = 'altSpeed';
  mtServer    = 'serverOptions';
  mtConnOpts  = 'connectionOptions';
  mtInfo      = 'infoPane';

// System colors, translucent ones are blended with the window background
function MacColor(AColor: TMacColor): TColor;
// Only draws the part inside AClip
procedure MacFillRoundRect(ACanvas: TCanvas; const R, AClip: TRect; ARadius: double; AColor: TColor);
// Stretches ABitmap to R and rounds off the corners
procedure MacDrawRounded(ACanvas: TCanvas; const R: TRect; ARadius: double; ABitmap: TBitmap);

// Replaces the first images of the list, in the order of the img* constants in main.pas
procedure MacLoadSymbols(AImages: TCustomImageList);
// True once after the system switched between light and dark or changed the accent color
function MacAppearanceChanged: boolean;
procedure MacSetMenuBarIcon(ATrayIcon: TCustomTrayIcon);

procedure MacSetToolbarAction(const AIdentifier: string; AAction: TAction);
procedure MacSetConnectionsMenu(AMenu: TPopupMenu; const ACaption: string);
// Copies the state of the actions to the toolbar. Cheap when nothing changed.
procedure MacSyncToolbar(AForm: TCustomForm; const ATitle, ASubtitle: string);
procedure MacShowToolbar(AForm: TCustomForm; AVisible: boolean);

procedure MacInitSearch(AOnSearch: TMacSearchEvent);
procedure MacSetSearch(AForm: TCustomForm; const AText: string; AEnabled: boolean);
procedure MacFocusSearch(AForm: TCustomForm);
function MacSearchFocused(AForm: TCustomForm): boolean;

// Views draw outside of their bounds by default. A grid must not, that is
// where its scroll bars are.
procedure MacClipToBounds(AControl: TWinControl);
// The Dock shows the icon of the bundle instead of Application.Icon
procedure MacUseBundleIcon;
// Removes the borders around the panels
procedure MacFlatStatusBar(AStatusBar: TStatusBar);

// Moves About and Settings to the application menu
procedure MacSetAppMenu(AAbout, ASettings: TMenuItem);

implementation

uses
  Math, IntfGraphics, GraphType, LCLType, MacOSAll,
  CocoaAll, CocoaConfig, CocoaUtils, CocoaGDIObjects, CocoaWindows, CocoaToolBar,
  CocoaPrivate, CocoaStatusBar, Cocoa_Extra;

const
  SIdConnections = 'connections';
  SIdSearch      = 'search';
  // AppKit's own identifiers
  SIdSpace       = 'NSToolbarSpaceItem';
  SIdFlexible    = 'NSToolbarFlexibleSpaceItem';

  ToolbarItemStylePlain     = 0;
  ToolbarItemStyleProminent = 1;
  // Added to the tag of an item, its index, while its action is checked
  CheckedTag = 100;
  SymbolWeightMedium: double = 0.23;

type
  // Newer than the AppKit headers of Free Pascal and Lazarus
  NSColorSystem = objccategory external (NSColor)
    class function controlAccentColor: NSColor; message 'controlAccentColor';
    class function systemBlueColor: NSColor; message 'systemBlueColor';
    class function systemGreenColor: NSColor; message 'systemGreenColor';
    class function systemOrangeColor: NSColor; message 'systemOrangeColor';
    class function systemRedColor: NSColor; message 'systemRedColor';
    class function systemGrayColor: NSColor; message 'systemGrayColor';
    class function separatorColor: NSColor; message 'separatorColor';
    class function unemphasizedSelectedContentBackgroundColor: NSColor;
      message 'unemphasizedSelectedContentBackgroundColor';
    class function alternatingContentBackgroundColors: NSArray;
      message 'alternatingContentBackgroundColors';
  end;

  NSImageSymbolConfiguration = objcclass external (NSObject)
    class function configurationWithPointSize_weight(ASize, AWeight: CGFloat): NSImageSymbolConfiguration;
      message 'configurationWithPointSize:weight:';
  end;

  NSImageSymbols = objccategory external (NSImage)
    function imageWithSymbolConfiguration(AConfig: NSImageSymbolConfiguration): NSImage;
      message 'imageWithSymbolConfiguration:';
  end;

  NSToolbarItemNew = objccategory external (NSToolbarItem)
    procedure setHidden(AHidden: ObjCBOOL); message 'setHidden:';
    function isHidden: ObjCBOOL; message 'isHidden';
    procedure setStyle(AStyle: NSInteger); message 'setStyle:';
  end;

  NSSearchToolbarItemNew = objccategory external (NSSearchToolbarItem)
    procedure beginSearchInteraction; message 'beginSearchInteraction';
  end;

  NSWindowNew = objccategory external (NSWindow)
    function subtitle: NSString; message 'subtitle';
    procedure setSubtitle(ASubtitle: NSString); message 'setSubtitle:';
  end;

  { TMacToolbarTarget }

  // Gets the clicks of all toolbar items
  TMacToolbarTarget = objcclass(NSObject)
  public
    procedure itemClicked(sender: id); message 'transguiItemClicked:';
    procedure searchChanged(sender: id); message 'transguiSearchChanged:';
  end;

  TToolbarItem = record
    Identifier: string;
    Symbol: string;
    // shown instead of Symbol while the action is checked
    CheckedSymbol: string;
    Action: TAction;
  end;

var
  ToolbarItems: array[0..11] of TToolbarItem = (
    (Identifier: mtSidebar;  Symbol: 'sidebar.left';          CheckedSymbol: ''; Action: nil),
    (Identifier: mtAdd;      Symbol: 'plus';                  CheckedSymbol: ''; Action: nil),
    (Identifier: mtAddLink;  Symbol: 'link';                  CheckedSymbol: ''; Action: nil),
    (Identifier: mtStart;    Symbol: 'play';                  CheckedSymbol: ''; Action: nil),
    (Identifier: mtStop;     Symbol: 'pause';                 CheckedSymbol: ''; Action: nil),
    (Identifier: mtRemove;   Symbol: 'trash';                 CheckedSymbol: ''; Action: nil),
    (Identifier: mtMoveUp;   Symbol: 'arrow.up';              CheckedSymbol: ''; Action: nil),
    (Identifier: mtMoveDown; Symbol: 'arrow.down';            CheckedSymbol: ''; Action: nil),
    (Identifier: mtAltSpeed; Symbol: 'tortoise';              CheckedSymbol: 'tortoise.fill'; Action: nil),
    (Identifier: mtServer;   Symbol: 'slider.horizontal.3';   CheckedSymbol: ''; Action: nil),
    (Identifier: mtConnOpts; Symbol: 'server.rack';           CheckedSymbol: ''; Action: nil),
    (Identifier: mtInfo;     Symbol: 'rectangle.bottomthird.inset.filled'; CheckedSymbol: ''; Action: nil)
  );
  Target: TMacToolbarTarget = nil;
  ConnectionsMenu: TPopupMenu = nil;
  ConnectionsCaption: string = '';
  OnSearch: TMacSearchEvent = nil;

  Colors: array[TMacColor] of TColor;
  ColorsValid: boolean = False;

{ Colors }

type
  NSViewNew = objccategory external (NSView)
    procedure setClipsToBounds(newValue: ObjCBOOL); message 'setClipsToBounds:';
  end;

  TAppearanceBlock = reference to procedure; cdecl; cblock;

  NSAppearanceNew = objccategory external (NSAppearance)
    procedure performAsCurrentDrawingAppearance(block: TAppearanceBlock);
      message 'performAsCurrentDrawingAppearance:';
  end;

// Dynamic colors resolve to the appearance of the current drawing context,
// so code that runs outside of drawing has to choose one
procedure RunWithAppearance(ABlock: TAppearanceBlock);
begin
  NSApplication(NSApp).effectiveAppearance.performAsCurrentDrawingAppearance(ABlock);
end;

function ToColor(AColor: NSColor; ABackground: TColor): TColor;
var
  c: NSColor;
  r, g, b, a: CGFloat;

  function Blend(v: CGFloat; back: byte): byte;
  begin
    Result:=EnsureRange(Round((v*a + back/255*(1 - a))*255), 0, 255);
  end;

begin
  Result:=ABackground;
  if AColor = nil then exit;
  c:=AColor.colorUsingColorSpaceName(NSDeviceRGBColorSpace);
  if c = nil then exit;
  c.getRed_green_blue_alpha(@r, @g, @b, @a);
  Result:=RGBToColor(Blend(r, Red(ABackground)), Blend(g, Green(ABackground)), Blend(b, Blue(ABackground)));
end;

procedure ResolveColors; cdecl;
var
  back: TColor;
  rows: NSArray;
begin
  back:=ToColor(NSColor.textBackgroundColor, clWhite);
  Colors[mcAccent]:=ToColor(NSColor.controlAccentColor, back);
  Colors[mcFinished]:=ToColor(NSColor.systemGreenColor, back);
  Colors[mcTrack]:=ToColor(NSColor.quaternaryLabelColor, back);
  Colors[mcSelection]:=ToColor(NSColor.controlAccentColor.colorWithAlphaComponent(0.25), back);
  Colors[mcSeparator]:=ToColor(NSColor.separatorColor, back);
  Colors[mcSecondaryText]:=ToColor(NSColor.secondaryLabelColor, back);
  Colors[mcSidebar]:=ToColor(NSColor.windowBackgroundColor, back);
  Colors[mcSidebarSelection]:=ToColor(NSColor.unemphasizedSelectedContentBackgroundColor, back);
  Colors[mcAlternateRow]:=back;
  rows:=NSColor.alternatingContentBackgroundColors;
  if (rows <> nil) and (rows.count > 1) then
    Colors[mcAlternateRow]:=ToColor(NSColor(rows.objectAtIndex(1)), back);
  ColorsValid:=True;
end;

procedure UpdateColors;
begin
  RunWithAppearance(@ResolveColors);
end;

function MacColor(AColor: TMacColor): TColor;
begin
  if not ColorsValid then
    UpdateColors;
  Result:=Colors[AColor];
end;

function MacAppearanceChanged: boolean;
var
  old: array[TMacColor] of TColor;
begin
  old:=Colors;
  Result:=ColorsValid;
  UpdateColors;
  Result:=Result and not CompareMem(@old, @Colors, SizeOf(old));
end;

{ Shapes }

function ToNSRect(const R: TRect): NSRect;
begin
  Result:=NSMakeRect(R.Left, R.Top, R.Right - R.Left, R.Bottom - R.Top);
end;

function RoundPath(const R: TRect; ARadius: double): NSBezierPath;
begin
  ARadius:=Min(ARadius, Min(R.Right - R.Left, R.Bottom - R.Top)/2);
  Result:=NSBezierPath.bezierPathWithRoundedRect_xRadius_yRadius(ToNSRect(R), ARadius, ARadius);
end;

procedure MacFillRoundRect(ACanvas: TCanvas; const R, AClip: TRect; ARadius: double; AColor: TColor);
var
  ctx: NSGraphicsContext;
  c: TColor;
begin
  if (R.Right <= R.Left) or (R.Bottom <= R.Top) or (ACanvas.Handle = 0) then exit;
  c:=ColorToRGB(AColor);
  NSGraphicsContext.classSaveGraphicsState;
  try
    ctx:=TCocoaContext(ACanvas.Handle).ctx;
    NSGraphicsContext.setCurrentContext(ctx);
    ctx.instanceSaveGraphicsState;
    try
      NSBezierPath.clipRect(ToNSRect(AClip));
      NSColor.colorWithDeviceRed_green_blue_alpha(Red(c)/255, Green(c)/255, Blue(c)/255, 1).setFill;
      RoundPath(R, ARadius).fill;
    finally
      ctx.instanceRestoreGraphicsState;
    end;
  finally
    NSGraphicsContext.classRestoreGraphicsState;
  end;
end;

procedure MacDrawRounded(ACanvas: TCanvas; const R: TRect; ARadius: double; ABitmap: TBitmap);
var
  ctx: NSGraphicsContext;
begin
  if (R.Right <= R.Left) or (R.Bottom <= R.Top) or (ACanvas.Handle = 0) then exit;
  ctx:=TCocoaContext(ACanvas.Handle).ctx;
  NSGraphicsContext.classSaveGraphicsState;
  try
    NSGraphicsContext.setCurrentContext(ctx);
    ctx.instanceSaveGraphicsState;
    try
      RoundPath(R, ARadius).addClip;
      ACanvas.StretchDraw(R, ABitmap);
    finally
      ctx.instanceRestoreGraphicsState;
    end;
  finally
    NSGraphicsContext.classRestoreGraphicsState;
  end;
end;

{ Symbols }

type
  TSymbolColor = (scText, scBlue, scGreen, scOrange, scRed, scGray);
  TListSymbol = record
    Name: string;
    Color: TSymbolColor;
  end;

const
  SpinnerStart = 30;
  SpinnerFrames = 8;
  // An empty name keeps the image of the list
  ListSymbols: array[0..44] of TListSymbol = (
    (Name: 'plus';                    Color: scText),   // add torrent
    (Name: 'play';                    Color: scText),   // start
    (Name: 'pause';                   Color: scText),   // stop
    (Name: 'trash';                   Color: scText),   // remove
    (Name: 'info.circle';             Color: scText),   // General tab
    (Name: 'antenna.radiowaves.left.and.right'; Color: scText), // trackers
    (Name: 'person.2';                Color: scText),   // peers
    (Name: 'doc.on.doc';              Color: scText),   // files
    (Name: 'slider.horizontal.3';     Color: scText),   // daemon options
    (Name: 'arrow.down.circle.fill';  Color: scBlue),   // imgDown
    (Name: 'arrow.up.circle.fill';    Color: scGreen),  // imgSeed
    (Name: 'arrow.down.circle.fill';  Color: scRed),    // imgDownError
    (Name: 'arrow.up.circle.fill';    Color: scRed),    // imgSeedError
    (Name: 'exclamationmark.triangle.fill'; Color: scRed), // imgError
    (Name: 'checkmark.circle.fill';   Color: scGreen),  // imgDone
    (Name: 'moon.fill';               Color: scGray),   // imgInactive
    (Name: 'arrow.down.circle';       Color: scGray),   // imgDownQueue
    (Name: 'arrow.up.circle';         Color: scGray),   // imgSeedQueue
    (Name: 'network';                 Color: scText),   // connect
    (Name: 'tray.full.fill';          Color: scBlue),   // imgAll
    (Name: 'bolt.fill';               Color: scOrange), // imgActive
    (Name: 'link';                    Color: scText),   // add link
    (Name: 'folder.fill';             Color: scBlue),   // folder
    (Name: 'minus.circle';            Color: scGray),   // don't download
    (Name: 'arrow.down.circle';       Color: scOrange), // low priority
    (Name: 'equal.circle';            Color: scGreen),  // normal priority
    (Name: 'arrow.up.circle';         Color: scRed),    // high priority
    (Name: 'xmark.circle';            Color: scText),   // disconnect
    (Name: 'arrow.up.forward.app';    Color: scText),   // open file
    (Name: 'pause.circle.fill';       Color: scGray),   // imgStopped
    (Name: ''; Color: scGray), (Name: ''; Color: scGray), (Name: ''; Color: scGray),
    (Name: ''; Color: scGray), (Name: ''; Color: scGray), (Name: ''; Color: scGray),
    (Name: ''; Color: scGray), (Name: ''; Color: scGray), // spinner
    (Name: 'tortoise';                Color: scText),   // alternate speed limits
    (Name: 'bolt';                    Color: scText),   // force start
    (Name: 'arrow.up';                Color: scText),   // queue up
    (Name: 'arrow.down';              Color: scText),   // queue down
    (Name: 'clock.fill';              Color: scOrange), // waiting
    (Name: 'gearshape';               Color: scText),   // application options
    (Name: 'tag.fill';                Color: scBlue)    // label
  );

function SymbolImage(const AName: string): NSImage;
begin
  Result:=NSImage.imageWithSystemSymbolName_accessibilityDescription(StrToNSString(AName), nil);
end;

function SymbolColor(AColor: TSymbolColor): NSColor;
begin
  case AColor of
    scBlue:   Result:=NSColor.systemBlueColor;
    scGreen:  Result:=NSColor.systemGreenColor;
    scOrange: Result:=NSColor.systemOrangeColor;
    scRed:    Result:=NSColor.systemRedColor;
    scGray:   Result:=NSColor.systemGrayColor;
    else      Result:=NSColor.labelColor;
  end;
end;

// Draws the image, or the frame of a spinner if it is nil, and copies it to ABitmap
procedure RenderSymbol(AImage: NSImage; AColor: NSColor; AFrame, ASize: integer; ABitmap: TBitmap);
var
  rep: NSBitmapImageRep;
  size: NSSize;
  all, r: NSRect;
  scale: double;
  raw: TRawImage;
  intf: TLazIntfImage;
  x, y, a, i: integer;
  src, dst: PByte;
  path: NSBezierPath;
begin
  rep:=NSBitmapImageRep.alloc.initWithBitmapDataPlanes_pixelsWide_pixelsHigh__colorSpaceName_bytesPerRow_bitsPerPixel(
    nil, ASize, ASize, 8, 4, True, False, NSDeviceRGBColorSpace, ASize*4, 32);
  if rep = nil then exit;
  try
    all:=NSMakeRect(0, 0, ASize, ASize);
    NSGraphicsContext.classSaveGraphicsState;
    try
      NSGraphicsContext.setCurrentContext(NSGraphicsContext.graphicsContextWithBitmapImageRep(rep));
      if AImage <> nil then begin
        size:=AImage.size;
        scale:=Min(1, ASize/Max(size.width, size.height));
        r:=NSMakeRect((ASize - size.width*scale)/2, (ASize - size.height*scale)/2, size.width*scale, size.height*scale);
        AImage.drawInRect_fromRect_operation_fraction(r, NSZeroRect, NSCompositeSourceOver, 1);
        // Symbols are black, only their shape counts
        AColor.setFill;
        NSRectFillUsingOperation(all, NSCompositeSourceAtop);
      end
      else
        for i:=0 to SpinnerFrames - 1 do begin
          AColor.colorWithAlphaComponent(1 - 0.11*((AFrame - i + SpinnerFrames) mod SpinnerFrames)).setFill;
          path:=NSBezierPath.bezierPathWithOvalInRect(NSMakeRect(
            ASize*(0.5 + 0.34*Sin(2*Pi*i/SpinnerFrames)) - ASize*0.07,
            ASize*(0.5 + 0.34*Cos(2*Pi*i/SpinnerFrames)) - ASize*0.07, ASize*0.14, ASize*0.14));
          path.fill;
        end;
      NSGraphicsContext.currentContext.flushGraphics;
    finally
      NSGraphicsContext.classRestoreGraphicsState;
    end;

    raw.Init;
    raw.Description.Init_BPP32_B8G8R8A8_BIO_TTB(ASize, ASize);
    // ARGB in memory. The LCL loses the alpha channel of BGRA.
    raw.Description.ByteOrder:=riboMSBFirst;
    raw.CreateData(True);
    for y:=0 to ASize - 1 do begin
      src:=PByte(rep.bitmapData) + y*rep.bytesPerRow;
      dst:=raw.Data + y*ASize*4;
      for x:=0 to ASize - 1 do begin
        // premultiplied RGBA to plain ARGB
        a:=src[3];
        if a > 0 then begin
          dst[0]:=a;
          dst[1]:=Min(255, src[0]*255 div a);
          dst[2]:=Min(255, src[1]*255 div a);
          dst[3]:=Min(255, src[2]*255 div a);
        end;
        Inc(src, 4);
        Inc(dst, 4);
      end;
    end;
    intf:=TLazIntfImage.Create(raw, True);
    try
      ABitmap.LoadFromIntfImage(intf);
    finally
      intf.Free;
    end;
  finally
    rep.release;
  end;
end;

var
  // The argument for LoadSymbols, a block takes none
  SymbolList: TCustomImageList;

procedure LoadSymbols; cdecl;
var
  AImages: TCustomImageList absolute SymbolList;
  i, size: integer;
  img: NSImage;
  config: NSImageSymbolConfiguration;
  bmp: TBitmap;
  pool: NSAutoreleasePool;
begin
  pool:=NSAutoreleasePool.alloc.init;
  AImages.BeginUpdate;
  try
    AImages.Scaled:=True;
    size:=AImages.Width*2;
    AImages.RegisterResolutions([AImages.Width, size]);
    config:=NSImageSymbolConfiguration.configurationWithPointSize_weight(size*0.78, SymbolWeightMedium);
    for i:=0 to Min(High(ListSymbols), AImages.Count - 1) do begin
      img:=nil;
      if ListSymbols[i].Name <> '' then begin
        img:=SymbolImage(ListSymbols[i].Name);
        if img = nil then continue;
        img:=img.imageWithSymbolConfiguration(config);
      end
      else
        if (i < SpinnerStart) or (i >= SpinnerStart + SpinnerFrames) then
          continue;
      bmp:=TBitmap.Create;
      try
        RenderSymbol(img, SymbolColor(ListSymbols[i].Color), i - SpinnerStart, size, bmp);
        if bmp.Width = size then
          AImages.Replace(i, bmp, nil, True);
      finally
        bmp.Free;
      end;
    end;
  finally
    AImages.EndUpdate;
    pool.release;
  end;
end;

procedure MacLoadSymbols(AImages: TCustomImageList);
begin
  SymbolList:=AImages;
  RunWithAppearance(@LoadSymbols);
end;

procedure MacSetMenuBarIcon(ATrayIcon: TCustomTrayIcon);
const
  IconSize = 18;
  // The application icon as a line drawing, twice the size for Retina displays
  IconSvg: string =
    '<svg xmlns="http://www.w3.org/2000/svg" width="36" height="36" viewBox="0 0 18 18"><g fill="none" st' +
    'roke="#000" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"><path d="M4.4 1.6h9.2"' +
    ' stroke-width="1.8"/><path d="M9 1.6v9.2M6.3 8.3 9 11l2.7-2.7"/><path d="M6.4 5.2H5.1a1.5 1.5 0 0 0-' +
    '1.45 1.15L2 13.4v1.9a1.5 1.5 0 0 0 1.5 1.5h11a1.5 1.5 0 0 0 1.5-1.5v-1.9l-1.65-7.05A1.5 1.5 0 0 0 12' +
    '.9 5.2h-1.3M2 13.4h14"/></g></svg>';
var
  img: NSImage;
  bmp: TBitmap;
begin
  img:=NSImage.alloc.initWithData(NSData.dataWithBytes_length(PChar(IconSvg), Length(IconSvg)));
  if img = nil then exit;
  img.autorelease;
  bmp:=TBitmap.Create;
  try
    RenderSymbol(img, NSColor.blackColor, 0, IconSize*2, bmp);
    ATrayIcon.Icon.Assign(bmp);
  finally
    bmp.Free;
  end;
  if ATrayIcon.Icon.Handle = 0 then exit;
  // The LCL shows this very image. As a template it gets the color of the menu bar.
  img:=TCocoaBitmap(ATrayIcon.Icon.Handle).Image;
  img.setSize(NSMakeSize(IconSize, IconSize));
  img.setTemplate(True);
end;

{ TMacToolbarTarget }

procedure TMacToolbarTarget.itemClicked(sender: id);
var
  i: integer;
begin
  i:=NSToolbarItem(sender).tag mod CheckedTag;
  if (i < Low(ToolbarItems)) or (i > High(ToolbarItems)) then exit;
  // Exceptions must not reach AppKit
  try
    with ToolbarItems[i] do
      if (Action <> nil) and Action.Enabled then
        Action.Execute;
  except
    Application.HandleException(nil);
  end;
end;

procedure TMacToolbarTarget.searchChanged(sender: id);
begin
  try
    if Assigned(OnSearch) then
      OnSearch(NSStringToString(NSSearchField(sender).stringValue));
  except
    Application.HandleException(nil);
  end;
end;

{ Toolbar }

function FindToolbarItem(const AIdentifier: string): integer;
begin
  for Result:=Low(ToolbarItems) to High(ToolbarItems) do
    if ToolbarItems[Result].Identifier = AIdentifier then
      exit;
  Result:=-1;
end;

procedure SetItemText(AItem: NSToolbarItem; const ALabel, AToolTip: string);
var
  s: NSString;
begin
  s:=StrToNSString(ALabel);
  if (AItem.label_ = nil) or not AItem.label_.isEqualToString(s) then begin
    AItem.setLabel(s);
    AItem.setPaletteLabel(s);
  end;
  s:=StrToNSString(AToolTip);
  if (AItem.toolTip = nil) or not AItem.toolTip.isEqualToString(s) then
    AItem.setToolTip(s);
end;

procedure SyncItem(AItem: NSToolbarItem; const AData: TToolbarItem);
var
  s, hint: string;
  vis: boolean;
begin
  if AData.Action = nil then exit;
  s:=StringReplace(AData.Action.Caption, '&', '', [rfReplaceAll]);
  while (s <> '') and (s[Length(s)] = '.') do
    SetLength(s, Length(s) - 1);
  hint:=AData.Action.Hint;
  if hint = '' then
    hint:=s;
  SetItemText(AItem, s, hint);

  if boolean(AItem.isEnabled) <> AData.Action.Enabled then
    AItem.setEnabled(AData.Action.Enabled);
  vis:=AData.Action.Visible;
  if boolean(AItem.isHidden) = vis then
    AItem.setHidden(not vis);

  if (AData.CheckedSymbol <> '') and ((AItem.tag >= CheckedTag) <> AData.Action.Checked) then
    if AData.Action.Checked then begin
      AItem.setTag(AItem.tag + CheckedTag);
      AItem.setImage(SymbolImage(AData.CheckedSymbol));
      AItem.setStyle(ToolbarItemStyleProminent);
    end
    else begin
      AItem.setTag(AItem.tag - CheckedTag);
      AItem.setImage(SymbolImage(AData.Symbol));
      AItem.setStyle(ToolbarItemStylePlain);
    end;
end;

function CreateToolbarItem(const AIdentifier: string; const AItems: TCocoaConfigToolBarItems): NSToolbarItem;
var
  i: integer;
  id_: NSString;
  search: NSSearchToolbarItem;
  menu: NSMenuToolbarItem;
begin
  Result:=nil;
  if Target = nil then
    Target:=TMacToolbarTarget.alloc.init;
  id_:=StrToNSString(AIdentifier);

  if AIdentifier = SIdSearch then begin
    search:=NSSearchToolbarItem.alloc.initWithItemIdentifier(id_);
    search.searchField.setSendsWholeSearchString(False);
    search.searchField.setSendsSearchStringImmediately(True);
    search.searchField.setTarget(Target);
    search.searchField.setAction(ObjCSelector('transguiSearchChanged:'));
    search.setPreferredWidthForSearchField(200);
    search.autorelease;
    exit(search);
  end;

  if AIdentifier = SIdConnections then begin
    menu:=NSMenuToolbarItem.alloc.initWithItemIdentifier(id_);
    menu.setImage(SymbolImage('network'));
    menu.setShowsIndicator(True);
    if ConnectionsMenu <> nil then begin
      menu.setMenu(NSMenu(ConnectionsMenu.Handle));
      SetItemText(menu, ConnectionsCaption, ConnectionsCaption);
    end;
    menu.autorelease;
    exit(menu);
  end;

  i:=FindToolbarItem(AIdentifier);
  if i < 0 then exit;
  Result:=NSToolbarItem.alloc.initWithItemIdentifier(id_);
  Result.setTag(i);
  Result.setTarget(Target);
  Result.setAction(ObjCSelector('transguiItemClicked:'));
  // MacSyncToolbar sets the state
  Result.setAutovalidates(False);
  Result.setBordered(True);
  Result.setNavigational(AIdentifier = mtSidebar);
  Result.setImage(SymbolImage(ToolbarItems[i].Symbol));
  SyncItem(Result, ToolbarItems[i]);
  Result.autorelease;
end;

function FormWindow(AForm: TCustomForm): NSWindow;
begin
  Result:=nil;
  if (AForm <> nil) and AForm.HandleAllocated then
    Result:=TCocoaWindowContent(AForm.Handle).lclOwnWindow;
end;

procedure MacSetToolbarAction(const AIdentifier: string; AAction: TAction);
var
  i: integer;
begin
  i:=FindToolbarItem(AIdentifier);
  if i >= 0 then
    ToolbarItems[i].Action:=AAction;
end;

procedure MacSetConnectionsMenu(AMenu: TPopupMenu; const ACaption: string);
begin
  ConnectionsMenu:=AMenu;
  ConnectionsCaption:=ACaption;
end;

procedure MacSyncToolbar(AForm: TCustomForm; const ATitle, ASubtitle: string);
var
  win: NSWindow;
  item: NSToolbarItem;
  i: integer;
  s: NSString;
  menu: NSMenu;
  pool: NSAutoreleasePool;
begin
  win:=FormWindow(AForm);
  if win = nil then exit;
  pool:=NSAutoreleasePool.alloc.init;
  try
    if AForm.Caption <> ATitle then
      AForm.Caption:=ATitle;
    s:=StrToNSString(ASubtitle);
    if not win.subtitle.isEqualToString(s) then
      win.setSubtitle(s);
    if win.toolbar = nil then exit;
    for item in win.toolbar.items do begin
      if item.itemIdentifier.isEqualToString(StrToNSString(SIdConnections)) then begin
        if ConnectionsMenu <> nil then begin
          // The LCL may have created the menu again
          menu:=NSMenu(ConnectionsMenu.Handle);
          if NSMenuToolbarItem(item).menu <> menu then
            NSMenuToolbarItem(item).setMenu(menu);
          SetItemText(item, ConnectionsCaption, ConnectionsCaption);
        end;
        continue;
      end;
      i:=FindToolbarItem(NSStringToString(item.itemIdentifier));
      if i >= 0 then
        SyncItem(item, ToolbarItems[i]);
    end;
  finally
    pool.release;
  end;
end;

procedure MacShowToolbar(AForm: TCustomForm; AVisible: boolean);
var
  win: NSWindow;
begin
  AForm.HandleNeeded;
  win:=FormWindow(AForm);
  if (win <> nil) and (win.toolbar <> nil) then
    win.toolbar.setVisible(AVisible);
end;

{ Search }

function SearchItem(AForm: TCustomForm): NSSearchToolbarItem;
begin
  Result:=nil;
  if FormWindow(AForm) <> nil then
    Result:=NSSearchToolbarItem(TCocoaToolBarUtils.findItemByIdentifier(AForm, SIdSearch));
end;

procedure MacInitSearch(AOnSearch: TMacSearchEvent);
begin
  OnSearch:=AOnSearch;
end;

procedure MacSetSearch(AForm: TCustomForm; const AText: string; AEnabled: boolean);
var
  item: NSSearchToolbarItem;
  s: NSString;
begin
  item:=SearchItem(AForm);
  if item = nil then exit;
  s:=StrToNSString(AText);
  // Not while the user types, the text may still be on its way to OnSearch
  if (item.searchField.currentEditor = nil) and not item.searchField.stringValue.isEqualToString(s) then
    item.searchField.setStringValue(s);
  if boolean(item.searchField.isEnabled) <> AEnabled then
    item.searchField.setEnabled(AEnabled);
end;

procedure MacFocusSearch(AForm: TCustomForm);
var
  item: NSSearchToolbarItem;
begin
  item:=SearchItem(AForm);
  if item <> nil then
    item.beginSearchInteraction;
end;

function MacSearchFocused(AForm: TCustomForm): boolean;
var
  item: NSSearchToolbarItem;
begin
  item:=SearchItem(AForm);
  Result:=(item <> nil) and (item.searchField.currentEditor <> nil);
end;

procedure MacClipToBounds(AControl: TWinControl);
begin
  if AControl.HandleAllocated then
    NSObject(AControl.Handle).lclContentView.setClipsToBounds(True);
end;

procedure MacUseBundleIcon;
begin
  NSApplication(NSApp).setApplicationIconImage(nil);
end;

procedure MacFlatStatusBar(AStatusBar: TStatusBar);
begin
  AStatusBar.HandleNeeded;
  NSButtonCell(TCocoaStatusBar(AStatusBar.Handle).panelCell).setBordered(False);
  AStatusBar.Invalidate;
end;

procedure MacSetAppMenu(AAbout, ASettings: TMenuItem);
begin
  CocoaConfigMenu.appMenu.aboutItem:=AAbout;
  CocoaConfigMenu.appMenu.preferencesItem:=ASettings;
end;

procedure ConfigureMainWindow;
var
  i: integer;
  ids: TStringArray;
begin
  SetLength(CocoaConfigForms, 1);
  with CocoaConfigForms[0] do begin
    name:='MainForm';
    className:='TMainForm';
    isMainForm:=True;
    titleBar.transparent:=False;
    titleBar.separatorStyle:=NSTitlebarSeparatorStyleAutomatic;
    with toolBar do begin
      identifier:='TransguiMainToolbar';
      style:=NSWindowToolbarStyleUnified;
      displayMode:=NSToolbarDisplayModeIconOnly;
      allowsUserCustomization:=True;
      autosavesConfiguration:=True;
      itemCreator:=@CreateToolbarItem;
      // macOS puts neighbours in one glass capsule and starts a new one at a space
      defaultItemsIdentifiers:=TStringArray.Create(mtSidebar, SIdFlexible,
        SIdConnections, SIdSpace, mtAdd, mtAddLink, SIdSpace, mtStart, mtStop, mtRemove,
        SIdSpace, mtAltSpeed, mtServer, SIdSearch);
      ids:=TStringArray.Create(SIdConnections, SIdSearch, SIdSpace, SIdFlexible);
      for i:=Low(ToolbarItems) to High(ToolbarItems) do
        Insert(ToolbarItems[i].Identifier, ids, Length(ids));
      allowedItemsIdentifiers:=ids;
    end;
  end;
  // The window has no document, so no icon next to its title
  CocoaConfigGlobal.useIcon:=True;
end;

initialization
  ConfigureMainWindow;

end.

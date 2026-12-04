import { DeckSteamGame } from '../../model/DeckSteamLibrary';
import { SteamArtworkService } from '../../service/SteamArtworkService';
import { DeckArtwork } from './DeckArtwork';
import { DeckMotion } from './DeckMotion';

// ArkUI compositor animations: no JavaScript frame loop and no Android runtime.
@Component
export struct DeckBackdrop {
  @Prop games: DeckSteamGame[] = [];
  @Prop widthVp: number = 1000;
  @Prop heightVp: number = 650;
  @Prop portrait: boolean = false;
  @Prop artRevision: number = 0;
  @Prop @Watch('motionChanged') moving: boolean = false;
  @State private float0: number = 0;
  @State private float1: number = 0;
  @State private float2: number = 0;
  @State private drift: number = 0;
  @State private aurora: number = 0;
  @State private sheen: number = 0;
  private ready: boolean = false;
  private motionTimer: number = -1;
  aboutToAppear(): void { this.ready = true; this.motionChanged(); }
  aboutToDisappear(): void {
    this.ready = false;
    if (this.motionTimer >= 0) clearTimeout(this.motionTimer);
    this.motionTimer = -1;
  }
  private motionChanged(): void {
    if (this.motionTimer >= 0) clearTimeout(this.motionTimer);
    this.motionTimer = -1;
    if (!this.ready) return;
    this.getUIContext().animateTo({ duration: 0 }, (): void => {
      this.float0 = 0; this.float1 = 0; this.float2 = 0; this.drift = 0;
      this.aurora = 0; this.sheen = 0;
    });
    if (!this.moving) return;
    // aboutToAppear precedes build. Commit the initial transforms before animating.
    this.motionTimer = setTimeout((): void => {
      this.motionTimer = -1;
      if (!this.ready || !this.moving) return;
      this.startMotion();
    }, 50);
  }
  private startMotion(): void {
    this.getUIContext().animateTo({ duration: 9000, iterations: -1, playMode: PlayMode.Alternate, curve: DeckMotion.floatEase }, (): void => { this.float0 = 1; });
    this.getUIContext().animateTo({ duration: 11000, iterations: -1, playMode: PlayMode.Alternate, curve: DeckMotion.floatEase }, (): void => { this.float1 = 1; });
    this.getUIContext().animateTo({ duration: 13000, iterations: -1, playMode: PlayMode.Alternate, curve: DeckMotion.floatEase }, (): void => { this.float2 = 1; });
    this.getUIContext().animateTo({ duration: 40000, iterations: -1, curve: Curve.Linear }, (): void => { this.drift = 1; });
    this.getUIContext().animateTo({ duration: 9500, iterations: -1, playMode: PlayMode.Alternate, curve: DeckMotion.floatEase }, (): void => { this.aurora = 1; });
    this.getUIContext().animateTo({ duration: 5400, iterations: -1, curve: Curve.EaseInOut }, (): void => { this.sheen = 1; });
  }
  private ambientAccent(): string {
    if (this.games.length === 0) return '#321A9FFF';
    const accents = ['#38D4AF37', '#382EA8FF', '#38A78BFA', '#3834D399', '#38F59E0B'];
    const seed = this.games[0].name;
    let hash = 0;
    for (let i = 0; i < seed.length; i++) hash = (hash * 31 + seed.charCodeAt(i)) >>> 0;
    return accents[hash % accents.length];
  }
  private floatAt(index: number): number { return index === 0 ? this.float0 : index === 1 ? this.float1 : this.float2; }
  private fanHeight(index: number): number {
    return this.portrait ? Math.min(this.heightVp * 0.43, this.widthVp * 0.85) * [1, 0.9, 0.8][index] :
      this.heightVp * [0.62, 0.56, 0.50][index];
  }
  private fanX(index: number): number {
    return this.portrait ? this.widthVp * [0.25, 0.48, 0.09][index] : this.widthVp * [0.54, 0.70, 0.40][index];
  }
  private cover(game: DeckSteamGame): string {
    // Reading the revision makes an asynchronously committed cache entry reactive.
    return this.artRevision >= 0 ? SteamArtworkService.getInstance().resolve(game.appId, game.cover) : '';
  }
  private wallWidth(): number { return (this.widthVp * 0.97437 + this.heightVp * 0.22495) * 1.1; }
  private wallHeight(): number { return Math.max(this.heightVp * 2.4, (this.widthVp * 0.22495 + this.heightVp * 0.97437) * 1.1); }
  private perRun(): number { return Math.floor((this.wallHeight() + 14) / 182) + 1; }
  private indices(count: number): number[] {
    const values: number[] = [];
    for (let i = 0; i < count; i++) values.push(i);
    return values;
  }
  private wallGame(col: number, row: number): DeckSteamGame {
    return this.games[(col * 5 + (row % this.perRun()) * 3) % this.games.length];
  }
  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      // Dual breathing aurora gradients replace the flat dark void behind floating art.
      Column().width('100%').height('100%')
        .radialGradient({ center: ['70%', '34%'], radius: '68%', colors: [[this.ambientAccent(), 0], ['#141A9FFF', 0.48], ['#001A9FFF', 1]] })
        .translate({ x: -24 * this.aurora, y: 16 * this.aurora })
        .opacity(0.75 + 0.25 * this.aurora)
      Column().width('100%').height('100%')
        .radialGradient({ center: ['54%', '78%'], radius: '62%', colors: [['#261A9FFF', 0], ['#0F7259FF', 0.45], ['#000A0B0D', 1]] })
        .translate({ x: 22 * this.aurora, y: -18 * this.aurora })
        .opacity(0.65 + 0.3 * (1 - this.aurora))
      if (this.games.length > 0 && this.games.length < 4) {
        if (this.games.length === 1) {
          // Subtle glass depth card balances single-game libraries without inventing fake titles.
          Column().width(this.fanHeight(1) * 2 / 3).height(this.fanHeight(1)).borderRadius(16)
            .linearGradient({ angle: 145, colors: [['#281A9FFF', 0], ['#CC121720', 0.65], ['#B80D1016', 1]] })
            .border({ width: 1, color: '#24FFFFFF', radius: 16 })
            .shadow({ radius: 32, color: '#88000000', offsetY: 18 })
            .rotate({ angle: 7 + 1.6 * this.float1 })
            .position({ x: this.fanX(1), y: this.heightVp * (this.portrait ? 0.49 : 0.22) - 10 * this.float1 })
        }
        ForEach(this.games.slice(0, 3).reverse(), (game: DeckSteamGame, index: number) => {
          Stack({ alignContent: Alignment.TopStart }) {
            DeckArtwork({ name: game.name, source: this.cover(game), appId: 'backdrop-' + game.key })
            if (this.games.length - 1 - index === 0 && this.moving) {
              Column().width('46%').height('145%')
                .linearGradient({ angle: 90, colors: [['#00FFFFFF', 0], ['#3AFFFFFF', 0.5], ['#00FFFFFF', 1]] })
                .rotate({ angle: 18 })
                .translate({ x: (this.sheen * 3.8 - 1.2) * (this.fanHeight(0) * 2 / 3), y: -this.fanHeight(0) * 0.2 })
                .hitTestBehavior(HitTestMode.None)
            }
          }
            .width(this.fanHeight(this.games.length - 1 - index) * 2 / 3).height(this.fanHeight(this.games.length - 1 - index))
            .borderRadius(14).clip(true)
            .border({ width: 1, color: '#33FFFFFF', radius: 14 })
            .shadow({ radius: 36, color: '#B3000000', offsetY: 20 })
            .rotate({ angle: [-9, 5, -17][this.games.length - 1 - index] + 2 * this.floatAt(this.games.length - 1 - index) })
            .position({ x: this.fanX(this.games.length - 1 - index),
              y: this.heightVp * (this.portrait ? [0.43, 0.51, 0.56] : [0.14, 0.24, 0.30])[this.games.length - 1 - index] - 12 * this.floatAt(this.games.length - 1 - index) })
        }, (game: DeckSteamGame): string => game.key)
      } else if (this.games.length >= 4) {
        Row({ space: 14 }) {
          ForEach(this.indices(Math.floor((this.wallWidth() + 14) / 126) + 1), (col: number) => {
            Column({ space: 14 }) {
              ForEach(this.indices(this.perRun() * 2), (row: number) => {
                DeckArtwork({ name: this.wallGame(col, row).name, source: this.cover(this.wallGame(col, row)), appId: this.wallGame(col, row).appId })
                  .width(112).height(168)
              }, (row: number): string => row.toString())
            }.translate({ y: col % 2 === 0 ? -182 * this.perRun() * this.drift : 182 * this.perRun() * (this.drift - 1) })
          }, (col: number): string => col.toString())
        }.alignItems(VerticalAlign.Top).width(this.wallWidth()).height(this.wallHeight())
          .rotate({ angle: -13 }).position({ x: -(this.wallWidth() - this.widthVp) / 2, y: -(this.wallHeight() - this.heightVp) / 2 })
      } else {
        // An empty catalogue has no invented games or ownership claims.
        Column().width(this.portrait ? this.fanHeight(0) * 2 / 3 : this.heightVp * 0.38).height(this.portrait ? this.fanHeight(0) : this.heightVp * 0.56).borderRadius(18)
          .border({ width: 1, color: '#33FFFFFF', radius: 18 })
          .linearGradient({ angle: 145, colors: [['#261A9FFF', 0], ['#1C2B3A', 0.38], ['#10141B', 1]] })
          .shadow({ radius: 32, color: '#99000000', offsetY: 18 })
          .rotate({ angle: -12 + 2 * this.float0 }).position({ x: this.widthVp * (this.portrait ? 0.18 : 0.62), y: this.heightVp * (this.portrait ? 0.43 : 0.16) - 12 * this.float0 })
        Column().width(this.portrait ? this.fanHeight(0) * 2 / 3 : this.heightVp * 0.38).height(this.portrait ? this.fanHeight(0) : this.heightVp * 0.56).borderRadius(18)
          .border({ width: 1, color: '#24FFFFFF', radius: 18 })
          .linearGradient({ angle: 145, colors: [['#1D2836', 0], ['#121820', 1]] })
          .shadow({ radius: 28, color: '#80000000', offsetY: 16 })
          .rotate({ angle: 8 - this.float1 }).position({ x: this.widthVp * (this.portrait ? 0.42 : 0.76), y: this.heightVp * (this.portrait ? 0.51 : 0.22) - 12 * this.float1 })
      }
      Column().width('100%').height('100%')
        .linearGradient({ angle: this.portrait ? 180 : 90, colors: [['#F50A0B0D', 0], ['#D60A0B0D', 0.32], ['#360A0B0D', 0.66], ['#120A0B0D', 1]] })
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [['#000A0B0D', 0.55], ['#E60A0B0D', 1]] })
    }.width('100%').height('100%').clip(true).hitTestBehavior(HitTestMode.None).accessibilityLevel('no-hide-descendants')
  }
}

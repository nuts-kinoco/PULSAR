# PulsarProbe 0.4.0-probe

番地の表記一致・互換未確認。接続の有無や実機動作は判定しない。

## 対応範囲

- VB.NET の構造体配列を、コンストラクタの直接代入と全件走査から展開する。同じ表・添字の文字列／真偽値比較と入れ子の If・ElseIf・Else を評価し、表と呼出しの行を残す。
- 一意に特定できる関数の実引数を呼出し元ごとに追い、部分解決と未解決を分ける。公開関数等は `open-callers` を付ける。単一代入のローカル変数、整数の加減乗算と変換、定数範囲の For に対応する。展開上限は呼出し箇所ごとに合計256件。
- VB.NET／C# の完全修飾機器種を持つ呼出しを拾い、方向不明分は `registered` として照合から外す。書換え可能なフィールドは未解決とし、初期値の位置だけを示す。`APP_REF` と `REGISTERED` が参照明細。

## 限界

構文の限定的な静的解析。C# の変数追跡、間接呼出し、多段の引数転送、複雑な条件、部分範囲の表、任意の型変換には未対応。同名表やオーバーロードで過剰に未解決になりうる。外部コードや別名経由の変更、実行時の分岐・到達性は保証しない。

## 実行結果

- `C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /langversion:5 /out:out\PulsarProbeV4.exe src\PulsarProbeV4.cs`
- `src\TestProbeV4.ps1` で実 EXE を検査。架空入力50組、470検査合格。全件未解決を期待する陰性29組で偽番地0件。改名、部分解決、256件境界、入力ハッシュ不変を確認。試験入力残存0件。
- `TestProbeV3.reference.ps1` の入力を文字列として抽出。既存5参照の番地・方向・行をすべて維持。MATCH 3、TYPE_CHECK 1、BASE_CHECK 1、未解決4。例外なし。
- `out\PulsarProbeV4.exe` SHA-256 `402AB44D73091E1C5267205EDD9EABC31CEE01E007D642B13EA24F67D3C2A86A`。EXE は Git 管理外。GUI は未試験。

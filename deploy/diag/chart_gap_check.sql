-- READ-ONLY: chart gap check (nothing is changed). Run with: pgfile btrader-postgres deploy/diag/chart_gap_check.sql
\echo '== 1) BTCUSD markup (group markupBid points, news widening) =='
SELECT s.symbol, s.digits, g.name AS grp, g."markupBid", g."markupAsk", s."spreadMarkup", s."newsSpreadPoints"
FROM symbols s LEFT JOIN symbol_groups g ON g.id = s."groupId"
WHERE s.symbol ILIKE 'BTCUSD%';
\echo '== 2) newest stored M1 bars (what the chart history shows) =='
SELECT symbol, to_timestamp(t) AS bar_time, o, h, l, c
FROM market_candles WHERE symbol ILIKE 'BTCUSD%' AND tf = '1m'
ORDER BY t DESC LIMIT 5;

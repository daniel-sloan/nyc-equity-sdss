-- Remove the old 5-argument version so it doesn't coexist with the new
-- 6-argument version (otherwise calls using defaults become ambiguous).
DROP FUNCTION IF EXISTS sdss_api.fn_score_nyc_mcda(NUMERIC, NUMERIC, NUMERIC, NUMERIC, TEXT);

CREATE OR REPLACE FUNCTION sdss_api.fn_score_nyc_mcda(
  w_transit NUMERIC DEFAULT 0.34,
  w_ada     NUMERIC DEFAULT 0.33,
  w_parks   NUMERIC DEFAULT 0.33,
  min_score NUMERIC DEFAULT 0.00,
  method    TEXT    DEFAULT 'wlc',
  gamma_val NUMERIC DEFAULT 0.70
)
RETURNS TABLE (
  nta2020 TEXT,
  neighborhood TEXT,
  borough TEXT,
  stations_per_sqmi NUMERIC,
  pct_ada_nearby NUMERIC,
  pct_parkland NUMERIC,
  f_transit NUMERIC,
  f_ada NUMERIC,
  f_parks NUMERIC,
  sdss_score NUMERIC,
  boro_rank BIGINT,
  geom_wgs84 geometry(MultiPolygon, 4326)
)
LANGUAGE plpgsql STABLE AS $$
BEGIN
  IF method NOT IN ('wlc', 'fuzzy_and', 'fuzzy_gamma') THEN
    RAISE EXCEPTION 'Invalid MCDA method: % (expected wlc, fuzzy_and, or fuzzy_gamma)', method;
  END IF;

  IF gamma_val < 0 OR gamma_val > 1 THEN
    RAISE EXCEPTION 'gamma must lie within [0, 1] (received %)', gamma_val;
  END IF;

  IF method = 'wlc' AND ABS((w_transit + w_ada + w_parks) - 1.0) > 0.005 THEN
    RAISE EXCEPTION 'Stakeholder weights must sum to 1.0 (received %)', (w_transit + w_ada + w_parks);
  END IF;

  RETURN QUERY
  WITH scored AS (
    SELECT
      m.nta2020::TEXT,
      m.neighborhood::TEXT,
      m.borough::TEXT,
      m.stations_per_sqmi,
      m.pct_ada_nearby,
      m.pct_parkland,
      ROUND(m.f_transit::numeric, 4) AS ft,
      ROUND(m.f_ada::numeric, 4)     AS fa,
      ROUND(m.f_parks::numeric, 4)   AS fp,
      CASE
        WHEN method = 'fuzzy_and' THEN
          ROUND(LEAST(m.f_transit, m.f_ada, m.f_parks)::numeric, 4)
        WHEN method = 'fuzzy_gamma' THEN
          ROUND((
            POWER(1.0 - (1.0 - m.f_transit::float8) * (1.0 - m.f_ada::float8) * (1.0 - m.f_parks::float8), gamma_val::float8)
            * POWER(m.f_transit::float8 * m.f_ada::float8 * m.f_parks::float8, 1.0 - gamma_val::float8)
          )::numeric, 4)
        ELSE
          ROUND((m.f_transit * w_transit + m.f_ada * w_ada + m.f_parks * w_parks)::numeric, 4)
      END AS score,
      ST_Multi(ST_Transform(ST_SimplifyPreserveTopology(m.geom, 40), 4326)) AS g4326
    FROM sdss_api.mv_nta_equity_base AS m
  )
  SELECT
    s.nta2020, s.neighborhood, s.borough,
    s.stations_per_sqmi, s.pct_ada_nearby, s.pct_parkland,
    s.ft, s.fa, s.fp,
    s.score,
    RANK() OVER (PARTITION BY s.borough ORDER BY s.score DESC) AS boro_rank,
    s.g4326
  FROM scored AS s
  WHERE s.score >= min_score
  ORDER BY s.score DESC, s.neighborhood ASC;
END;
$$;

GRANT EXECUTE ON FUNCTION sdss_api.fn_score_nyc_mcda(NUMERIC, NUMERIC, NUMERIC, NUMERIC, TEXT, NUMERIC) TO sdss_reader;

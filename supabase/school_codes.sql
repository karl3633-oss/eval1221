-- 학교별 수업 코드 (TRD 4.7)
-- 학생은 코드를 입력해 자기 학교 화면으로 들어간다. 코드 표는 교사만 읽고 고칠 수 있고,
-- 학생(anon)은 아래 두 함수로 '코드가 맞는지'와 '코드를 쓰는지'만 알 수 있다.
-- 목적은 학교 구분이며, 외부인 차단(보안)이 아니다.

create table if not exists public.school_codes (
  school text primary key check (char_length(school) between 1 and 40),
  code   text not null check (char_length(code) between 2 and 20),
  updated_at timestamptz not null default now()
);
create unique index if not exists school_codes_code_key on public.school_codes (upper(code));

alter table public.school_codes enable row level security;
drop policy if exists "교사 수업 코드 관리" on public.school_codes;
create policy "교사 수업 코드 관리" on public.school_codes for all to authenticated
  using ((select public.is_teacher())) with check ((select public.is_teacher()));
grant select, insert, update, delete on public.school_codes to authenticated;

-- 코드 → 학교 이름 (틀리면 null). 대소문자, 앞뒤 공백 무시
create or replace function public.school_by_code(p_code text)
returns text language sql stable security definer set search_path = public as $$
  select school from public.school_codes where upper(code) = upper(btrim(coalesce(p_code, ''))) limit 1;
$$;
-- 코드를 하나라도 정했는지 (안 정했으면 예전처럼 학교를 고르는 화면)
create or replace function public.school_codes_enabled()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.school_codes);
$$;
revoke execute on function public.school_by_code(text) from public;
revoke execute on function public.school_codes_enabled() from public;
grant execute on function public.school_by_code(text) to anon, authenticated;
grant execute on function public.school_codes_enabled() to anon, authenticated;

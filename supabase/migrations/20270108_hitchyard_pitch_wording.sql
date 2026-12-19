-- Pitches name the show or publication itself (the Organization field often holds host names). Only addresses that the
-- organizations publish for these purposes are filled in; the rest publish a web form only.
create or replace function public.hy_pitch_text(p_strategy text, p_name text, p_org text, p_followup boolean default false) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare who text := p_name; subj text; ask text;
  intro text := E'We run The Broker Ops Desk, a free peer group for independent freight brokers. Each month we hold a 45-minute Freight Ops Roundtable on one real operational problem, such as missing PODs, carrier fall-offs or detention disputes.';
begin
  if p_strategy = 'speaking' then
    subj := 'Speaker idea for ' || who;
    ask := E'We would like to offer a short, practical session built from what brokers tell us in those calls. If ' || who || E' takes speaker ideas, who should we send a one-page outline to?';
  elsif p_strategy = 'publicity' then
    subj := 'Guest idea for ' || who;
    ask := E'We would like to offer your audience a short guest conversation or article on fixing missing PODs and carrier fall-offs, drawn from those calls. If that could fit ' || who || E', what format works best?';
  elsif p_strategy = 'events' then
    subj := 'Free roundtable for brokers at ' || who;
    ask := E'Is there a way to share the roundtable with attendees of ' || who || E', such as a community partner listing or an event calendar? Who is the right person to ask?';
  elsif p_strategy = 'advertising' then
    subj := 'Media kit and rates for ' || who;
    ask := E'Could you send your media kit and current rates for a small test placement aimed at independent freight brokers?';
  elsif p_strategy = 'networking' then
    subj := 'Working together with ' || who;
    ask := E'Is there a way for our members and ' || who || E' to work together, or a contact for community partnerships?';
  else
    return null;
  end if;
  if p_followup then
    return jsonb_build_object('subject', 'Re: ' || subj,
      'body', E'Hello,\n\nA quick follow-up on my note last week about ' || who || E'. If it is not a fit, a one-word reply is enough and we will not write again.\n\nThank you,');
  end if;
  return jsonb_build_object('subject', subj, 'body', E'Hello,\n\n' || intro || E'\n\n' || ask || E'\n\nThank you,');
end $$;

update public.hy_channels set name = 'Mid-America Trucking Show' where name = 'Mid-America Trucking Show call for speakers';
update public.hy_channels set name = 'Trucking Dive' where name = 'Trucking Dive advertising';
update public.hy_channels set name = 'Inbound Logistics' where name = 'Inbound Logistics newsletter ads';
update public.hy_channels set name = 'FreightWaves media' where name = 'FreightWaves media sponsorships';
update public.hy_channels set name = 'TIA 3PL Perspectives magazine' where name = 'TIA media kit and 3PL Magazine';

update public.hy_channels set email = 'levi@freightagentinsider.com', contact = 'Published in the show notes' where name = 'Freight Agent Insider podcast' and email = '';
update public.hy_channels set email = 'events@freightwaves.com', contact = 'FreightWaves events inbox' where name = 'Freight Brokerage Compliance Summit' and email = '';
update public.hy_channels set email = 'membership@tianet.org', contact = 'TIA membership inbox' where name = 'Transportation Intermediaries Association (TIA)' and email = '';
update public.hy_channels set email = 'advertising@industrydive.com', contact = 'Published on their advertise page' where name = 'Trucking Dive' and email = '';

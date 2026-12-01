import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { service } from "@ember/service";
import Category from "discourse/models/category";
import I18n, { i18n } from "discourse-i18n";
import { settings, themePrefix } from "virtual:theme";
import {
  fetchChallengeCategoryListing,
  findRoundTag,
  openRoundSummary,
  tagSlug,
} from "../api-initializers/spc-monthly-challenge";
import { isCategoriesHome } from "../lib/spc-home";
import {
  categoryListing,
  photoCard,
  usersById,
} from "../lib/spc-photo-cards";

const CARDS_PER_ROW = 5;

function t(key, options) {
  return i18n(themePrefix(`homepage.rows.${key}`), options);
}

function newestWithPhoto(topics) {
  return topics
    .filter((topic) => topic.image_url && !topic.pinned && !topic.unpinned)
    .sort((a, b) => new Date(b.created_at) - new Date(a.created_at))
    .slice(0, CARDS_PER_ROW);
}

const EVENTS_PER_ROW = 3;

// An all-day event is stored as a UTC calendar date (00:00 to 23:59:59Z), so
// it is formatted in UTC; in local time its last day reads as the next one.
function eventDate(value, allDay) {
  return new Intl.DateTimeFormat(I18n.currentLocale().replace("_", "-"), {
    day: "numeric",
    month: "short",
    ...(allDay && { timeZone: "UTC" }),
  }).format(new Date(value));
}

// Events that have not ended, soonest first. A running exhibition shows
// "until <end>" rather than a start date already in the past.
// ponytail: reads one page (30 newest topics); an event announced long
// before newer ones falls off it, so fetch with an event filter if that bites.
function upcomingEvents(topics) {
  const now = Date.now();
  return topics
    .filter((topic) => topic.event_starts_at)
    .filter(
      (topic) =>
        new Date(topic.event_ends_at || topic.event_starts_at) >= now
    )
    .sort((a, b) => new Date(a.event_starts_at) - new Date(b.event_starts_at))
    .slice(0, EVENTS_PER_ROW)
    .map((topic) => ({
      href: `/t/${topic.slug}/${Number(topic.id)}`,
      title: topic.title,
      date:
        new Date(topic.event_starts_at) < now && topic.event_ends_at
          ? t("until", {
              date: eventDate(topic.event_ends_at, topic.event_all_day),
            })
          : eventDate(topic.event_starts_at, topic.event_all_day),
    }));
}

/**
 * The Categories tab's rows (Phase E): newest Photo Feedback photos, the open
 * round's newest entries, the next Meetups & Photowalks events (a text line,
 * not cards: the category is a calendar), newest introductions. Each row is the "Needs
 * feedback" strip's card markup (lib/spc-photo-cards.js), and Discourse's own
 * category list is hidden while the rows are present. Our own markup only:
 * this page has no masonry list to disturb.
 *
 * Requests: the challenge listing is the one the Monthly Challenge door
 * already fetched; the other three go through the shared category-listing
 * cache. All four only once the rows are in the DOM, and one after another.
 */
export default class SpcHomeRows extends Component {
  @service router;

  @tracked rows = [];
  // True once loading finished with no row at all (every request failed,
  // typically a 429 from the server's rate limit): Discourse's own category
  // list then stays visible instead of a blank page.
  @tracked empty = false;

  get shouldShow() {
    return isCategoriesHome(this.router);
  }

  // items is { cards } for a photo row, { events } for the events line,
  // { prompt: true } for an open challenge round with no entries yet.
  row(categoryId, title, items, href) {
    const category = Category.findById(categoryId);
    if (
      !category ||
      !(items.cards?.length || items.events?.length || items.prompt)
    ) {
      return null;
    }
    return {
      key: categoryId,
      eyebrow: category.name,
      categoryHref: category.url,
      title,
      ...items,
      href: href || category.url,
    };
  }

  async feedbackRow() {
    const id = Number(settings.critique_category_id);
    const data = await categoryListing(id);
    const users = usersById(data);
    const cards = newestWithPhoto(data?.topic_list?.topics || []).map(
      (topic) => photoCard(topic, users)
    );
    return this.row(id, t("feedback"), { cards });
  }

  async challengeRow() {
    const id = Number(settings.challenge_category_id);
    const [round, data] = await Promise.all([
      openRoundSummary(),
      fetchChallengeCategoryListing(),
    ]);
    if (!round?.tagSlug) {
      return null;
    }
    const users = usersById(data);
    const entries = (data?.topic_list?.topics || []).filter(
      (topic) => tagSlug(findRoundTag(topic.tags)) === round.tagSlug
    );
    const cards = newestWithPhoto(entries).map((topic) =>
      photoCard(topic, users)
    );
    // A round that opened today has only its pinned brief: invite the first
    // entry rather than drop the row until one arrives.
    return this.row(
      id,
      t("challenge", { theme: round.theme }),
      cards.length ? { cards } : { prompt: true },
      round.url
    );
  }

  async introductionsRow() {
    const id = Number(settings.critique_intro_category_id);
    const data = await categoryListing(id);
    const users = usersById(data);
    const cards = newestWithPhoto(data?.topic_list?.topics || []).map(
      (topic) => photoCard(topic, users)
    );
    return this.row(id, t("introductions"), { cards });
  }

  async eventsRow() {
    const id = Number(settings.meetups_category_id);
    if (!Category.findById(id)) {
      return null;
    }
    const data = await categoryListing(id);
    const events = upcomingEvents(data?.topic_list?.topics || []);
    return this.row(id, t("upcoming"), { events });
  }

  // One row at a time, each shown as it arrives. Fired together, the four
  // listings plus the page's own requests trip the server's per-IP nginx
  // limit_req and come back 429 — staff worst, since mini-profiler doubles
  // every request.
  @action
  async loadRows() {
    const rows = [];
    for (const load of [
      this.feedbackRow,
      this.challengeRow,
      this.eventsRow,
      this.introductionsRow,
    ]) {
      const row = await load.call(this).catch(() => null);
      if (this.isDestroying) {
        return;
      }
      if (row) {
        rows.push(row);
        this.rows = [...rows];
      }
    }
    this.empty = !rows.length;
  }

  <template>
    {{#if this.shouldShow}}
      <div
        class="spc-home-rows {{if this.empty 'spc-home-rows--empty'}}"
        {{didInsert this.loadRows}}
      >
        {{#each this.rows key="key" as |row|}}
          <section class="spc-home-row" aria-label={{row.title}}>
            <div class="spc-home-row__head">
              <div>
                <a
                  class="spc-home-row__eyebrow"
                  href={{row.categoryHref}}
                >{{row.eyebrow}}</a>
                <h2 class="spc-home-row__title">{{row.title}}</h2>
              </div>
              <a class="spc-home-row__all" href={{row.href}}>
                {{t "see_all"}}
              </a>
            </div>
            {{#if row.events}}
              <ul class="spc-home-events">
                {{#each row.events as |event|}}
                  <li>
                    <a class="spc-home-events__event" href={{event.href}}>
                      <span class="spc-home-events__date">{{event.date}}</span>
                      <span class="spc-home-events__title">{{event.title}}</span>
                    </a>
                  </li>
                {{/each}}
              </ul>
            {{else if row.prompt}}
              <div class="spc-home-prompt">
                <span class="spc-home-prompt__text">{{t "be_first"}}</span>
                <a class="spc-button spc-button--primary" href="/submit">
                  {{i18n (themePrefix "monthly_challenge.submit_photo")}}
                </a>
              </div>
            {{else}}
              <div class="spc-needs-feedback__row spc-home-row__cards">
                {{#each row.cards as |card|}}
                  <a class="spc-needs-feedback__card" href={{card.href}}>
                    <img src={{card.image}} alt="" loading="lazy" />
                    <span class="spc-needs-feedback__title">{{card.title}}</span>
                    <span class="spc-needs-feedback__by">{{card.by}}</span>
                  </a>
                {{/each}}
              </div>
            {{/if}}
          </section>
        {{/each}}
      </div>
    {{/if}}
  </template>
}

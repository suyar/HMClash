import { Want, WantAgent, wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import nativeVpn from 'libhmvpn.so';

const STATUS_ID = 941;

interface Traffic {
  up: number;
  down: number;
}

function speed(bytes: number): string {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  let index = 0;
  while (bytes >= 1024 && index < units.length - 1) {
    bytes /= 1024;
    index++;
  }
  return bytes.toFixed(0) + ' ' + units[index] + '/s';
}

export class VpnStatus {
  private timer: number = -1;
  private revision: number = 0;
  private title: string = '';
  private stop: string = '';
  private token: string = '';
  private onlyProxy: boolean = false;
  private previous: string = '';
  private refreshed: number = 0;
  private openAgent?: WantAgent;
  private stopAgent?: WantAgent;
  private pending: Promise<void> = Promise.resolve();

  private bundle: string;

  constructor(bundle: string) {
    this.bundle = bundle;
  }

  configure(raw: string): void {
    const values = JSON.parse(raw) as string[];
    if (!values.length) {
      this.close();
      return;
    }
    if (values.length !== 4) return;
    // API 26 retains the previous action button on an in-place notification update.
    if (this.timer !== -1 && this.token !== values[2]) this.close();
    this.title = values[0];
    this.stop = values[1];
    this.token = values[2];
    this.onlyProxy = values[3] === 'true';
    this.stopAgent = undefined;
    this.previous = '';
    this.revision++;
    clearInterval(this.timer);
    this.timer = setInterval(() => this.refresh(), 3000);
    this.refresh();
  }

  close(): Promise<void> {
    this.revision++;
    clearInterval(this.timer);
    this.timer = -1;
    this.pending = this.pending.then(() => notificationManager.cancel(STATUS_ID)).catch(() => {});
    return this.pending;
  }

  private refresh(): void {
    const revision = this.revision;
    this.pending = this.pending.then(() => this.publish(revision)).catch((error: BusinessError) => {
      hilog.warn(0, 'HMClash', 'Status notification failed %{public}d', error.code);
    });
  }

  private agent(token: string): Promise<WantAgent> {
    const want: Want = { bundleName: this.bundle, abilityName: 'EntryAbility' };
    if (token) want.parameters = { hmStop: token };
    return wantAgent.getWantAgent({
      wants: [want],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: token ? STATUS_ID + 1 : STATUS_ID,
      actionFlags: [wantAgent.WantAgentFlags.CANCEL_PRESENT_FLAG, wantAgent.WantAgentFlags.CONSTANT_FLAG]
    });
  }

  private async publish(revision: number): Promise<void> {
    if (revision !== this.revision || nativeVpn.state() !== 2) return;
    const traffic = JSON.parse(nativeVpn.traffic(this.onlyProxy)) as Traffic;
    const text = '↑ ' + speed(traffic.up) + '    ↓ ' + speed(traffic.down);
    if (text === this.previous && Date.now() - this.refreshed < 30000) return;
    if (!this.openAgent) this.openAgent = await this.agent('');
    if (revision !== this.revision) return;
    const request: notificationManager.NotificationRequest = {
      id: STATUS_ID,
      notificationSlotType: notificationManager.SlotType.OTHER_TYPES,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: { title: this.title, text: text }
      },
      isAlertOnce: true,
      autoDeletedTime: Date.now() + 60000,
      tapDismissed: false,
      wantAgent: this.openAgent
    };
    if (this.stop && this.token) {
      if (!this.stopAgent) {
        const agent = await this.agent(this.token);
        if (revision !== this.revision) return;
        this.stopAgent = agent;
      }
      request.actionButtons = [{ title: this.stop, wantAgent: this.stopAgent }];
    }
    await notificationManager.publish(request);
    if (revision === this.revision) {
      this.previous = text;
      this.refreshed = Date.now();
    }
  }
}

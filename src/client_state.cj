package snailjob

/**
 * 客户端生命周期；临时通信或存储故障由健康快照独立呈现。
 *
 * @author hzf01
 * @date 2026-12-18
 */
public enum ClientState <: Equatable<ClientState> {
    Created | Starting | Running | Paused | Closing | Closed | Failed

    /** 返回稳定的生命周期名称，供日志和健康探针使用。 */
    public func name(): String {
        return match (this) {
            case Created => "created"
            case Starting => "starting"
            case Running => "running"
            case Paused => "paused"
            case Closing => "closing"
            case Closed => "closed"
            case Failed => "failed"
        }
    }

    /**
     * 比较生命周期值。
     * @param that 待比较的另一生命周期。
     */
    public override operator func ==(that: ClientState): Bool {
        name() == that.name()
    }

    /**
     * 判断生命周期值是否不同。
     * @param that 待比较的另一生命周期。
     */
    public override operator func !=(that: ClientState): Bool {
        !(this == that)
    }
}
